import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:fake_async/fake_async.dart';
import 'package:zcash_wallet/src/core/config/rpc_endpoint_config.dart';
import 'package:zcash_wallet/src/providers/automatic_rpc_endpoint_selection.dart';
import 'package:zcash_wallet/src/providers/gift_card_birthday_verifier.dart';

const stardust = 'https://us.zec.stardust.rest:443';
const stardustEu = 'https://eu.zec.stardust.rest:443';
const stardustKr = 'https://kr.zec.stardust.rest:443';
const rocksNa = 'https://na.zec.rocks:443';
const rocksSa = 'https://sa.zec.rocks:443';
const rocksGlobal = 'https://zec.rocks:443';
const rocks = 'https://eu.zec.rocks:443';
const fastz = 'https://rpc.fastz.cash:443';
final activation = BigInt.from(3428143);

void main() {
  void timedTest(String name, void Function(FakeAsync, Harness) body) {
    test(name, () {
      fakeAsync((time) {
        final h = Harness();
        final start = h.now;
        h.clock = () => start.add(time.elapsed);
        h.elapsed = () => time.elapsed;
        body(time, h);
      });
    });
  }

  for (final late in [false, true]) {
    timedTest(
      'deadline queue distinguishes timely and late replies (late=$late)',
      (time, h) {
        h.urls = [stardust, rocks];
        final release = Completer<void>();
        h.respond = (url) async {
          await release.future;
          return [h.sample(url)];
        };
        if (!late) {
          // Native cancellation cleanup can finish before the collector gets its
          // next turn. Model the event loop being busy after replies are queued.
          h.afterProbeCancelled = () => scheduleMicrotask(() {
            time.elapseBlocking(const Duration(milliseconds: 2));
          });
        }
        GiftCardBirthdayProof? proof;
        Object? error;
        h
            .verify(
              budget: const Duration(seconds: 30),
              probeTimeout: const Duration(seconds: 60),
            )
            .then<void>(
              (value) {
                proof = value;
              },
              onError: (Object e) {
                error = e;
              },
            );
        time.flushMicrotasks();
        time.elapse(const Duration(milliseconds: 29999));
        if (late) time.elapseBlocking(const Duration(milliseconds: 2));
        release.complete();
        time.flushMicrotasks();
        expect(time.elapsed, greaterThan(const Duration(seconds: 30)));
        if (late) {
          expect(proof, isNull);
          expect(error, isStateError);
          expect(h.received, isEmpty);
        } else {
          expect(error, isNull);
          expect(
            proof?.evidence,
            GiftCardBirthdayEvidence.independentOperators,
          );
        }
        expect(time.nonPeriodicTimerCount, 0);
      },
    );
  }

  for (final tor in [false, true]) {
    final budget = Duration(seconds: tor ? 60 : 30);
    final timeout = Duration(seconds: tor ? 20 : 10);
    final delay = Duration(seconds: tor ? 12 : 4);
    timedTest('healthy slow peers succeed before the full budget (tor=$tor)', (
      time,
      h,
    ) {
      h.urls = [stardust, rocks];
      h.respond = (url) async {
        await Future<void>.delayed(delay);
        return [h.sample(url)];
      };
      GiftCardBirthdayProof? proof;
      h
          .verify(tor: tor, budget: budget, probeTimeout: timeout)
          .then((value) => proof = value);
      time.flushMicrotasks();
      time.elapse(delay - const Duration(milliseconds: 1));
      expect(proof, isNull);
      time.elapse(const Duration(milliseconds: 1));
      expect(proof?.evidence, GiftCardBirthdayEvidence.independentOperators);
      expect(time.elapsed, lessThan(budget));
      expect(h.requests, hasLength(2));
      expect(h.cancelled, containsAll(h.ids));
    });

    timedTest('the overall deadline caps stalled requests (tor=$tor)', (
      time,
      h,
    ) {
      h.urls = [stardust, rocks];
      final gates = <Completer<List<RpcEndpointCandidateSample>>>[];
      h.respond = (_) {
        final gate = Completer<List<RpcEndpointCandidateSample>>();
        gates.add(gate);
        return gate.future;
      };
      Object? error;
      h
          .verify(tor: tor, budget: budget, probeTimeout: budget * 2)
          .then<void>(
            (_) => fail('unresponsive peers cannot agree'),
            onError: (Object e) {
              error = e;
            },
          );
      time.flushMicrotasks();
      time.elapse(budget - const Duration(milliseconds: 1));
      expect(error, isNull);
      time.elapse(const Duration(milliseconds: 1));
      expect(error, isStateError);
      expect(h.cancelled, containsAll(h.ids));
      for (final gate in gates) {
        gate.complete([]);
      }
      time.flushMicrotasks();
      expect(time.nonPeriodicTimerCount, 0);
    });
  }

  timedTest(
    'expires and refreshes a fast receipt while a slow peer is pending',
    (time, h) {
      h.urls = [stardust, rocks];
      h.respond = (url) async {
        if (url == rocks) {
          await Future<void>.delayed(const Duration(seconds: 12));
        }
        return [h.sample(url)];
      };
      GiftCardBirthdayProof? proof;
      h
          .verify(
            tor: true,
            budget: const Duration(seconds: 60),
            probeTimeout: const Duration(seconds: 20),
          )
          .then((value) => proof = value);
      time.flushMicrotasks();
      time.elapse(const Duration(seconds: 4));
      expect(h.requests.where((url) => url == stardust), hasLength(1));
      time.elapse(const Duration(seconds: 6));
      expect(h.requests.where((url) => url == stardust), hasLength(3));
      expect(proof, isNull);
      time.elapse(const Duration(seconds: 2));
      expect(proof?.observedAt, h.now.subtract(const Duration(seconds: 2)));
      expect(proof?.evidence, GiftCardBirthdayEvidence.independentOperators);
      expect(h.requests.where((url) => url == rocks), hasLength(1));
      expect(time.nonPeriodicTimerCount, 0);
    },
  );

  timedTest('phase transition preserves a pending request and its deadline', (
    time,
    h,
  ) {
    h.urls = [stardust, rocks];
    h.respond = (url) async {
      if (url == rocks) {
        await Future<void>.delayed(const Duration(milliseconds: 5500));
      }
      return [h.sample(url)];
    };
    GiftCardBirthdayProof? proof;
    h
        .verify(
          budget: const Duration(seconds: 8),
          probeTimeout: const Duration(seconds: 6),
        )
        .then((value) => proof = value);
    time.flushMicrotasks();
    final pendingId = h.ids[h.requests.indexOf(rocks)];
    time.elapse(const Duration(milliseconds: 4500));
    expect(proof, isNull);
    expect(h.cancelled, isNot(contains(pendingId)));
    expect(h.requests.where((url) => url == rocks), hasLength(1));
    time.elapse(const Duration(seconds: 1));
    expect(proof?.evidence, GiftCardBirthdayEvidence.independentOperators);
    expect(h.requests.where((url) => url == rocks), hasLength(1));
    expect(h.cancelled, contains(pendingId));
    expect(time.nonPeriodicTimerCount, 0);
  });

  timedTest('a stale reply cannot renew a receipt or cause a refresh loop', (
    time,
    h,
  ) {
    h.urls = [stardust, rocks];
    final old = h.sample(stardust);
    h.respond = (url) async {
      if (url == stardust) return [old];
      await Future<void>.delayed(const Duration(seconds: 12));
      return [h.sample(url)];
    };
    Object? error;
    h
        .verify(
          tor: true,
          budget: const Duration(seconds: 60),
          probeTimeout: const Duration(seconds: 20),
        )
        .then<void>(
          (_) => fail('an old receipt must not form agreement'),
          onError: (Object e) {
            error = e;
          },
        );
    time.flushMicrotasks();
    time.elapse(const Duration(seconds: 12));
    expect(error, isStateError);
    expect(
      h.requests.where((url) => url == stardust).length,
      lessThanOrEqualTo(3),
    );
    expect(time.nonPeriodicTimerCount, 0);
  });

  timedTest(
    'Tor gives a queued operator a turn before refreshing an expired peer',
    (time, h) {
      final pending = Completer<List<RpcEndpointCandidateSample>>();
      h.respond = (url) async {
        if (url == rocks) return pending.future;
        if (url == fastz) {
          await Future<void>.delayed(const Duration(seconds: 12));
        }
        return [h.sample(url)];
      };
      GiftCardBirthdayProof? proof;
      h
          .verify(
            tor: true,
            budget: const Duration(seconds: 60),
            probeTimeout: const Duration(seconds: 20),
          )
          .then((value) => proof = value);
      time.flushMicrotasks();
      expect(h.requests.take(3), [stardust, rocks, fastz]);
      time.elapse(const Duration(seconds: 12));
      expect(proof?.evidence, GiftCardBirthdayEvidence.independentOperators);
      expect(h.requests, [stardust, rocks, fastz, stardust]);
      expect(h.maxActive, lessThanOrEqualTo(2));
      pending.complete([]);
      time.flushMicrotasks();
      expect(time.nonPeriodicTimerCount, 0);
    },
  );

  timedTest(
    'queued independent conflict is drained before regional agreement',
    (time, h) {
      h.urls = [stardust, stardustEu, rocks];
      h.heights[rocks] = 3500000;
      final pending = Completer<List<RpcEndpointCandidateSample>>();
      h.respond = (url) {
        if (url == rocks) return pending.future;
        if (url == stardustEu) pending.complete([h.sample(rocks)]);
        return Future.value([h.sample(url)]);
      };
      Object? error;
      h
          .verify(
            observations: [h.sample(stardust)],
            budget: const Duration(seconds: 8),
            probeTimeout: const Duration(seconds: 6),
          )
          .then<void>(
            (_) => fail('a received conflict cannot be bypassed'),
            onError: (Object e) {
              error = e;
            },
          );
      time.flushMicrotasks();
      time.elapse(const Duration(seconds: 4));
      expect(error, isStateError);
      expect(
        h.received.map((sample) => sample.url),
        containsAll([rocks, stardustEu]),
      );
      expect(time.nonPeriodicTimerCount, 0);
    },
  );

  timedTest(
    'cancellation after transition revokes carried requests and late replies',
    (time, h) {
      final pending = <(String, Completer<List<RpcEndpointCandidateSample>>)>[];
      h.respond = (url) {
        final gate = Completer<List<RpcEndpointCandidateSample>>();
        pending.add((url, gate));
        return gate.future;
      };
      Object? error;
      h
          .verify(
            tor: true,
            budget: const Duration(seconds: 60),
            probeTimeout: const Duration(seconds: 20),
          )
          .then<void>(
            (_) => fail('cancelled collection cannot agree'),
            onError: (Object e) {
              error = e;
            },
          );
      time.flushMicrotasks();
      time.elapse(const Duration(seconds: 31));
      expect(error, isNull);
      h.stop.complete();
      time.flushMicrotasks();
      expect(error, isStateError);
      expect(h.cancelled, containsAll(h.ids));
      for (final (url, gate) in pending) {
        gate.complete([h.sample(url)]);
      }
      time.flushMicrotasks();
      expect(h.received, isEmpty);
      expect(time.nonPeriodicTimerCount, 0);
    },
  );

  test('ignores 908431 and uses two independent normal tips', () async {
    final h = Harness();
    h.heights[stardust] = 908431;
    final proof = await h.verify();
    expect(proof.tip, BigInt.from(3620254));
    expect(proof.birthday(activation), BigInt.from(3620244));
  });

  test(
    'allows explicit distinct regions when independent peers are unavailable',
    () async {
      final h = Harness()..urls = [stardust, stardustEu, rocks, fastz];
      h.failures.addAll([rocks, fastz]);
      final proof = await h.verify();
      expect(proof.evidence, GiftCardBirthdayEvidence.regionalFallback);
      expect(proof.tip, BigInt.from(3620254));
      expect(h.requests, containsAll([rocks, fastz, stardust, stardustEu]));
    },
  );

  test(
    'a permitted pool with only one operator can use two explicit regions',
    () async {
      final h = Harness()..urls = [stardust, stardustEu];
      expect(
        (await h.verify()).evidence,
        GiftCardBirthdayEvidence.regionalFallback,
      );
    },
  );

  test(
    'North and South America are distinct despite the shared UI group',
    () async {
      final h = Harness()..urls = [rocksNa, rocksSa];
      expect(
        (await h.verify()).evidence,
        GiftCardBirthdayEvidence.regionalFallback,
      );
    },
  );

  test('global aliases cannot count as distinct regions', () async {
    final h = Harness()..urls = [rocksGlobal, rocks];
    await expectLater(h.verify(), throwsStateError);
  });

  test(
    'prefers slower independent agreement over fast regional agreement',
    () async {
      final h = Harness()..urls = [stardust, stardustEu, rocks, fastz];
      h.respond = (url) async {
        if (url == rocks || url == fastz) {
          await Future<void>.delayed(const Duration(milliseconds: 20));
        }
        return [h.sample(url)];
      };
      expect(
        (await h.verify()).evidence,
        GiftCardBirthdayEvidence.independentOperators,
      );
    },
  );

  test(
    'conflicting independent replies prohibit same-operator fallback',
    () async {
      final h = Harness()..urls = [stardust, stardustEu, rocks];
      h.heights[rocks] = 3500000;
      await expectLater(h.verify(), throwsStateError);
    },
  );

  test(
    'expiring conflict evidence cannot authorize regional fallback',
    () async {
      final h = Harness()..urls = [stardust, stardustEu, rocks];
      h.heights[rocks] = 3500000;
      final seeds = [h.sample(stardust), h.sample(rocks)];
      h.failures.add(rocks);
      final later = h.now.add(const Duration(seconds: 6));
      h.respond = (url) async {
        h.now = later;
        return [h.sample(url)];
      };
      await expectLater(h.verify(observations: seeds), throwsStateError);
    },
  );

  test(
    'healthy third regions are not excluded by a fixed two-host cap',
    () async {
      final h = Harness()..urls = [stardust, stardustEu, stardustKr, rocks];
      h.failures.addAll([stardust, stardustEu]);
      expect(
        (await h.verify()).evidence,
        GiftCardBirthdayEvidence.independentOperators,
      );
      expect(h.requests, contains(stardustKr));
    },
  );

  test(
    'unknown regional order rotates between verification attempts',
    () async {
      final first = Harness()..urls = [stardust, stardustEu, stardustKr, rocks];
      final second = Harness()
        ..urls = [stardust, stardustEu, stardustKr, rocks];
      await first.verify(rotation: 0);
      await second.verify(rotation: 1);
      String initialStardust(Harness h) => h.requests.firstWhere(
        (url) => automaticRpcEndpointOperatorForUrl(url) == 'stardust',
      );
      expect(initialStardust(first), isNot(initialStardust(second)));
    },
  );

  test('recently failed regions rank behind healthy alternatives', () async {
    final h = Harness()..urls = [stardust, stardustEu, rocks];
    await h.verify(preferredUrl: stardust, recentFailures: {stardust});
    expect(
      h.requests.firstWhere(
        (url) => automaticRpcEndpointOperatorForUrl(url) == 'stardust',
      ),
      stardustEu,
    );
  });

  test(
    'recent success latency orders regional candidates without trusting old tips',
    () async {
      final h = Harness()..urls = [stardust, stardustEu, rocks];
      final sample = RpcEndpointCandidateSample(
        url: stardustEu,
        height: BigInt.from(3620254),
        observedAt: h.now.subtract(const Duration(seconds: 6)),
        latency: const Duration(milliseconds: 10),
      );
      await h.verify(observations: [sample]);
      expect(
        h.requests.firstWhere(
          (url) => automaticRpcEndpointOperatorForUrl(url) == 'stardust',
        ),
        stardustEu,
      );
      expect(h.requests, contains(rocks));
    },
  );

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

  for (final regional in [false, true]) {
    for (final skew in [-6, -5, 5, 6]) {
      test(
        'five-block tolerance boundary (regional=$regional, skew=$skew)',
        () async {
          final peer = regional ? stardustEu : rocks;
          final h = Harness()..urls = [stardust, peer];
          h.heights[peer] = 3620254 + skew;
          if (skew.abs() > 5) {
            await expectLater(h.verify(), throwsStateError);
          } else {
            final proof = await h.verify();
            final lower = skew < 0 ? 3620254 + skew : 3620254;
            expect(proof.tip, BigInt.from(lower));
            expect(proof.birthday(activation), BigInt.from(lower - 10));
            expect(
              proof.evidence,
              regional
                  ? GiftCardBirthdayEvidence.regionalFallback
                  : GiftCardBirthdayEvidence.independentOperators,
            );
          }
        },
      );
    }
  }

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

  test(
    'Tor gives the third operator a turn before a retry and reserves fallback time',
    () async {
      final h = Harness()..urls = [rocks, fastz, stardust, stardustEu];
      final waiting = <String, Completer<List<RpcEndpointCandidateSample>>>{};
      h.respond = (url) {
        if (url == rocks || url == fastz) {
          return (waiting[url] = Completer<List<RpcEndpointCandidateSample>>())
              .future;
        }
        return Future.value([h.sample(url)]);
      };
      final proof = await h.verify(
        tor: true,
        budget: const Duration(milliseconds: 160),
      );
      expect(proof.evidence, GiftCardBirthdayEvidence.regionalFallback);
      expect(h.requests.take(3).toList(), [rocks, fastz, stardust]);
      expect(h.requests, contains(stardustEu));
      for (final gate in waiting.values) {
        if (!gate.isCompleted) gate.complete([]);
      }
    },
  );

  test('conflict recovery spreads fallback slots across operators', () async {
    final h = Harness()
      ..urls = [stardust, stardustEu, stardustKr, rocks, rocksNa, fastz];
    h.heights[stardust] = 3500000;
    h.heights[rocksNa] = 3500000;
    final seeds = [h.sample(stardust), h.sample(rocks)];
    h.failures.add(fastz);
    final gates = <Completer<List<RpcEndpointCandidateSample>>>[];
    h.respond = (url) {
      if (automaticRpcEndpointOperatorForUrl(url) == 'stardust') {
        final gate = Completer<List<RpcEndpointCandidateSample>>();
        gates.add(gate);
        return gate.future;
      }
      return Future.value([h.sample(url)]);
    };
    try {
      final proof = await h.verify(
        observations: seeds,
        budget: const Duration(milliseconds: 300),
      );
      expect(proof.evidence, GiftCardBirthdayEvidence.independentOperators);
      // The first independent phase only requests the unobserved Fastz host.
      final fallbackOperators = h.requests
          .skip(1)
          .take(3)
          .map(automaticRpcEndpointOperatorForUrl)
          .toSet();
      expect(fallbackOperators, containsAll(['stardust', 'zec-rocks']));
    } finally {
      for (final gate in gates) {
        gate.complete([]);
      }
    }
  });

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
  DateTime _now = DateTime.utc(2026, 11, 30);
  DateTime Function()? clock;
  Duration Function()? elapsed;
  DateTime get now => clock?.call() ?? _now;
  set now(DateTime value) => _now = value;
  List<String> urls = [stardust, rocks, fastz];
  final heights = {
    stardust: 3620254,
    stardustEu: 3620254,
    stardustKr: 3620254,
    rocksNa: 3620254,
    rocksSa: 3620254,
    rocksGlobal: 3620254,
    rocks: 3620255,
    fastz: 3620254,
  };
  final failures = <String>{};
  final requests = <String>[];
  final ids = <String>[];
  final cancelled = <String>[];
  final received = <RpcEndpointCandidateSample>[];
  void Function()? afterProbeCancelled;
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
    Duration? probeTimeout,
    int rotation = 0,
    String? preferredUrl,
    Set<String> recentFailures = const {},
  }) => verifyGiftCardBirthday(
    candidates: [
      for (final url in urls)
        RpcEndpointConfig(networkName: 'main', lightwalletdUrl: url),
    ],
    observations: observations,
    rotation: rotation,
    preferredUrl: preferredUrl,
    recentFailures: recentFailures,
    minimumTip: minimum ?? activation,
    network: 'main',
    tor: tor,
    budget: budget,
    probeTimeout: probeTimeout ?? budget,
    elapsed: elapsed,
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
    cancelProbe: (id) {
      cancelled.add(id);
      afterProbeCancelled?.call();
    },
    onObservation: received.add,
    cancelled: stop.future,
    requireCurrent: () {
      if (stop.isCompleted) throw StateError('cancelled');
    },
    selectionPrefix: 'test',
  );
}
