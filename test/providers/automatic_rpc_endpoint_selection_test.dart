import 'package:zcash_wallet/src/features/onboarding/import/restore_discovery_attempt.dart';
import 'package:zcash_wallet/src/rust/api/restore.dart';
import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zcash_wallet/src/core/config/rpc_endpoint_config.dart';
import 'package:zcash_wallet/src/providers/app_security_provider.dart';
import 'package:zcash_wallet/src/providers/automatic_rpc_endpoint_selection.dart';
import 'package:zcash_wallet/src/providers/gift_card_birthday_verifier.dart';
import 'package:zcash_wallet/src/providers/network_privacy_provider.dart';
import 'package:zcash_wallet/src/providers/rpc_endpoint_failover_provider.dart';
import 'package:zcash_wallet/src/providers/rpc_endpoint_provider.dart';
import 'package:zcash_wallet/src/providers/sync_failure.dart';

const _eu = 'https://eu.zec.stardust.rest:443';
const _kr = 'https://kr.zec.stardust.rest:443';
const _us = 'https://us.zec.stardust.rest:443';
const _custom = RpcEndpointConfig(
  networkName: 'main',
  lightwalletdUrl: 'https://private.example:443',
  presetId: kCustomRpcEndpointPresetId,
);
const _torReady = NetworkPrivacyState(
  torEnabled: true,
  status: NetworkPrivacyConnectionStatus.connected,
);

RpcEndpointCandidateSample _sample(
  String url, [
  int ms = 100,
  int height = 100,
]) => RpcEndpointCandidateSample(
  url: url,
  height: BigInt.from(height),
  latency: Duration(milliseconds: ms),
);

Future<void> _flush() async {
  for (var i = 0; i < 4; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  for (final cancel in [false, true]) {
    test(
      'restore preparation ${cancel ? "cancels" : "times out"} only its wait while a shared selection continues',
      () async {
        final h = _Harness();
        final pending = Completer<List<RpcEndpointCandidateSample>>();
        h.respond = (_) => pending.future;
        final attempt = RestoreDiscoveryAttempt.withToken(
          BigInt.one,
          const Duration(milliseconds: 80),
          (_) {},
        );
        var enteredDiscovery = false;
        final result = h.notifier.runWithRestoreEndpointFallback(
          attempt: attempt,
          operation: 'test restore',
          shouldFallback: (_) => false,
          action: (_) async {
            enteredDiscovery = true;
            return 1;
          },
        );
        final expected = expectLater(
          result,
          throwsA(
            isA<RestoreDiscoveryException>().having(
              (e) => e.failure,
              'failure',
              cancel
                  ? RestoreDiscoveryFailure.cancelled
                  : RestoreDiscoveryFailure.timedOut,
            ),
          ),
        );
        await _flush();
        expect(h.calls, isNotEmpty);
        expect(
          h.calls.first.totalTimeout,
          greaterThan(const Duration(milliseconds: 80)),
        );
        final shared = h.notifier.ensureReady();
        if (cancel) attempt.cancel();
        await expected;
        expect(h.cancelled, isEmpty);
        expect(enteredDiscovery, isFalse);
        pending.complete([for (final url in h.calls.first.urls) _sample(url)]);
        await shared;
        expect(
          h.container.read(rpcEndpointFailoverProvider).automaticReady,
          isTrue,
        );
      },
    );
  }
  test(
    'an explicit Retry bypasses selection backoff and performs a new probe',
    () async {
      final h = _Harness();
      h.respond = (_) async => [];
      await expectLater(h.notifier.ensureReady(), throwsA(anything));
      final calls = h.calls.length;
      h.respond = (call) async => [for (final url in call.urls) _sample(url)];
      final attempt = RestoreDiscoveryAttempt.withToken(
        BigInt.one,
        const Duration(seconds: 1),
        (_) {},
      );
      expect(
        await h.notifier.runWithRestoreEndpointFallback(
          attempt: attempt,
          operation: 'retry test',
          shouldFallback: (_) => false,
          action: (_) async => 7,
        ),
        7,
      );
      expect(h.calls.length, greaterThan(calls));
      attempt.close();
    },
  );
  test(
    'a Connection from a per-RPC deadline can use the remaining fallback budget',
    () async {
      final h = _Harness();
      final attempt = RestoreDiscoveryAttempt.withToken(
        BigInt.one,
        const Duration(seconds: 1),
        (_) {},
      );
      var calls = 0;
      final result = await h.notifier.runWithRestoreEndpointFallback(
        attempt: attempt,
        operation: 'RPC deadline',
        shouldFallback: (error) =>
            error is RestoreDiscoveryException &&
            error.failure == RestoreDiscoveryFailure.connection,
        action: (_) async {
          if (++calls == 1) {
            throw const RestoreDiscoveryException(
              RestoreDiscoveryFailure.connection,
            );
          }
          return 9;
        },
      );
      expect(result, 9);
      expect(calls, 2);
      attempt.close();
    },
  );
  for (final failure in [
    RestoreDiscoveryFailure.privateFailed,
    RestoreDiscoveryFailure.privateUnavailable,
    RestoreDiscoveryFailure.local,
    RestoreDiscoveryFailure.panic,
  ]) {
    test('$failure does not cool down or switch a healthy endpoint', () async {
      final h = _Harness();
      final attempt = RestoreDiscoveryAttempt.withToken(
        BigInt.one,
        const Duration(seconds: 1),
        (_) {},
      );
      await expectLater(
        h.notifier.runWithRestoreEndpointFallback(
          attempt: attempt,
          operation: 'non transport failure',
          shouldFallback: (error) =>
              error is RestoreDiscoveryException &&
              error.failure == RestoreDiscoveryFailure.connection,
          action: (_) async => throw RestoreDiscoveryException(failure),
        ),
        throwsA(isA<RestoreDiscoveryException>()),
      );
      expect(h.container.read(rpcEndpointFailoverProvider).lastFailure, isNull);
      expect(
        h.container.read(rpcEndpointFailoverProvider).automaticReady,
        isTrue,
      );
      attempt.close();
    });
  }
  test('restore Tor route wait consumes the preparation budget', () async {
    final h = _Harness(
      route: const NetworkPrivacyState(
        torEnabled: true,
        status: NetworkPrivacyConnectionStatus.connecting,
      ),
    );
    final attempt = RestoreDiscoveryAttempt.withToken(
      BigInt.one,
      const Duration(milliseconds: 30),
      (_) {},
    );
    await expectLater(
      h.notifier.runWithRestoreEndpointFallback(
        attempt: attempt,
        operation: 'test restore',
        shouldFallback: (_) => false,
        action: (_) async => 1,
      ),
      throwsA(
        isA<RestoreDiscoveryException>().having(
          (e) => e.failure,
          'failure',
          RestoreDiscoveryFailure.timedOut,
        ),
      ),
    );
    expect(h.calls, isEmpty);
  });

  group('mandatory Gift Card birthdays', () {
    final activation = BigInt.from(3428143);
    for (final tor in [false, true]) {
      test(
        'Gift request budgets are separate from Automatic selection (tor=$tor)',
        () async {
          final h = _Harness(
            route: tor ? _torReady : const NetworkPrivacyState.off(),
            settings: const AutomaticRpcEndpointSettings(
              directBudget: Duration(milliseconds: 1),
              torBudget: Duration(milliseconds: 1),
              directProbeTimeout: Duration(milliseconds: 1),
              torProbeTimeout: Duration(milliseconds: 1),
            ),
          );
          final pending =
              <(_Call, Completer<List<RpcEndpointCandidateSample>>)>[];
          h.fullRespond = (call) {
            final gate = Completer<List<RpcEndpointCandidateSample>>();
            pending.add((call, gate));
            return gate.future;
          };
          final result = h.notifier.getGiftCardBirthdayHeight(
            activationHeight: activation,
          );
          await _flush();
          expect(pending, hasLength(tor ? 2 : 3));
          for (final (call, _) in pending) {
            expect(call.probeTimeout, Duration(seconds: tor ? 20 : 10));
            expect(call.totalTimeout, call.probeTimeout);
          }
          for (final (call, gate) in pending) {
            gate.complete([
              for (final url in call.urls)
                RpcEndpointCandidateSample(
                  url: url,
                  height: BigInt.from(3620254),
                  latency: Duration.zero,
                  observedAt: h.now,
                ),
            ]);
          }
          expect(await result, BigInt.from(3620244));
        },
      );
    }

    test('Gift defaults preserve independent Automatic budgets', () {
      const gift = GiftCardBirthdaySettings();
      const automatic = AutomaticRpcEndpointSettings();
      expect(gift.directBudget, const Duration(seconds: 30));
      expect(gift.torBudget, const Duration(seconds: 60));
      expect(gift.observationMaxAge, const Duration(seconds: 5));
      expect(automatic.directBudget, const Duration(seconds: 6));
      expect(automatic.torBudget, const Duration(seconds: 15));
    });

    _Harness giftHarness() {
      final h = _Harness();
      h.fullRespond = (call) async => [
        for (final url in call.urls)
          RpcEndpointCandidateSample(
            url: url,
            height: BigInt.from(3620254),
            latency: Duration.zero,
            observedAt: h.now,
          ),
      ];
      return h;
    }

    test(
      'coalesces requests and reuses completed proof for one minute',
      () async {
        final h = giftHarness();
        final results = await Future.wait(
          List.generate(
            5,
            (_) => h.notifier.getGiftCardBirthdayHeight(
              activationHeight: activation,
            ),
          ),
        );
        expect(results.toSet(), {BigInt.from(3620244)});
        final calls = h.fullCalls.length;
        expect(calls, 3);
        expect(
          await h.notifier.getGiftCardBirthdayHeight(
            activationHeight: activation,
          ),
          BigInt.from(3620244),
        );
        expect(h.fullCalls.length, calls);
        // Reuse after the separate five-second observation window has closed.
        h.now = h.now.add(const Duration(seconds: 30));
        await h.notifier.getGiftCardBirthdayHeight(
          activationHeight: activation,
        );
        expect(h.fullCalls.length, calls);
        h.now = h.now.add(const Duration(seconds: 29));
        await h.notifier.getGiftCardBirthdayHeight(
          activationHeight: activation,
        );
        expect(h.fullCalls.length, calls);
        // Reads do not renew the original agreement's receipt time.
        h.now = h.now.add(const Duration(seconds: 1));
        await h.notifier.getGiftCardBirthdayHeight(
          activationHeight: activation,
        );
        expect(h.fullCalls.length, greaterThan(calls));
      },
    );

    test(
      'unverified six-second-old observations cannot form a new proof',
      () async {
        final h = giftHarness();
        h.fullRespond = (call) async => [
          for (final url in call.urls)
            RpcEndpointCandidateSample(
              url: url,
              height: BigInt.from(3620254),
              latency: Duration.zero,
              observedAt: h.now.subtract(const Duration(seconds: 6)),
            ),
        ];
        await expectLater(
          h.notifier.getGiftCardBirthdayHeight(activationHeight: activation),
          throwsStateError,
        );
      },
    );

    test(
      'regional fallback is cached when other operators are unavailable',
      () async {
        final h = giftHarness();
        h.fullRespond = (call) async => [
          for (final url in call.urls)
            if (automaticRpcEndpointOperatorForUrl(url) == 'stardust')
              RpcEndpointCandidateSample(
                url: url,
                height: BigInt.from(3620254),
                latency: Duration.zero,
                observedAt: h.now,
              ),
        ];
        expect(
          await h.notifier.getGiftCardBirthdayHeight(
            activationHeight: activation,
          ),
          BigInt.from(3620244),
        );
        final calls = h.fullCalls.length;
        h.now = h.now.add(const Duration(seconds: 30));
        expect(
          await h.notifier.getGiftCardBirthdayHeight(
            activationHeight: activation,
          ),
          BigInt.from(3620244),
        );
        expect(h.fullCalls.length, calls);
      },
    );

    test('a higher wallet scan floor cannot reuse an older proof', () async {
      final h = giftHarness();
      await h.notifier.getGiftCardBirthdayHeight(activationHeight: activation);
      await expectLater(
        h.notifier.getGiftCardBirthdayHeight(
          activationHeight: activation,
          scannedHeight: BigInt.from(3621000),
        ),
        throwsStateError,
      );
    });

    test('lock cancels proof collection and rejects late responses', () async {
      final h = giftHarness();
      final gates = <(_Call, Completer<List<RpcEndpointCandidateSample>>)>[];
      h.fullRespond = (call) {
        final gate = Completer<List<RpcEndpointCandidateSample>>();
        gates.add((call, gate));
        return gate.future;
      };
      final result = h.notifier.getGiftCardBirthdayHeight(
        activationHeight: activation,
      );
      final checked = expectLater(result, throwsStateError);
      await _flush();
      h.security.publish(
        const AppSecurityState(isPasswordConfigured: true, isUnlocked: false),
      );
      await checked;
      expect(h.cancelled, isNotEmpty);
      for (final (call, gate) in gates) {
        gate.complete([
          for (final url in call.urls)
            RpcEndpointCandidateSample(
              url: url,
              height: BigInt.from(3620254),
              latency: Duration.zero,
              observedAt: h.now,
            ),
        ]);
      }
      await _flush();
      h.security.publish(
        const AppSecurityState(isPasswordConfigured: false, isUnlocked: false),
      );
      h.fullRespond = (_) async => [];
      await expectLater(
        h.notifier.getGiftCardBirthdayHeight(activationHeight: activation),
        throwsStateError,
      );
    });

    test('lock revokes completed proof before its one-minute expiry', () async {
      final h = giftHarness();
      await h.notifier.getGiftCardBirthdayHeight(activationHeight: activation);
      h.now = h.now.add(const Duration(seconds: 30));
      h.security.publish(
        const AppSecurityState(isPasswordConfigured: true, isUnlocked: false),
      );
      h.security.publish(
        const AppSecurityState(isPasswordConfigured: true, isUnlocked: true),
      );
      h.fullRespond = (_) async => [];
      await expectLater(
        h.notifier.getGiftCardBirthdayHeight(activationHeight: activation),
        throwsStateError,
      );
    });

    test('route change revokes cached proof', () async {
      final h = giftHarness();
      await h.notifier.getGiftCardBirthdayHeight(activationHeight: activation);
      h.privacy.publish(_torReady);
      h.fullRespond = (_) async => [];
      await expectLater(
        h.notifier.getGiftCardBirthdayHeight(activationHeight: activation),
        throwsStateError,
      );
    });

    test(
      'preference change revokes cached proof and custom remains isolated',
      () async {
        final h = giftHarness();
        await h.notifier.getGiftCardBirthdayHeight(
          activationHeight: activation,
        );
        final before = h.fullCalls.length;
        h.endpoint.publish(_custom);
        expect(await h.notifier.getGiftCardBirthdayHeight(), BigInt.from(100));
        expect(h.heightReads, [(_custom.normalizedLightwalletdUrl, 'main')]);
        expect(h.fullCalls.length, before);
      },
    );

    test(
      'manual preset can use its already allowed independent fallbacks',
      () async {
        final h = _Harness(
          endpoint: const RpcEndpointConfig(
            networkName: 'main',
            lightwalletdUrl: _eu,
            presetId: 'eu-zec-stardust',
          ),
        );
        h.fullRespond = (call) async => [
          for (final url in call.urls)
            RpcEndpointCandidateSample(
              url: url,
              height: BigInt.from(3620254),
              latency: Duration.zero,
              observedAt: h.now,
            ),
        ];
        expect(
          await h.notifier.getGiftCardBirthdayHeight(
            activationHeight: activation,
          ),
          BigInt.from(3620244),
        );
        expect(h.calls, isEmpty);
      },
    );
  });

  group('Custom Gift Card birthday privacy', () {
    void onlyCustom(_Harness h, RpcEndpointConfig endpoint, {int reads = 1}) {
      expect(
        h.heightReads,
        List.filled(reads, (endpoint.normalizedLightwalletdUrl, 'main')),
      );
      expect(h.calls, isEmpty);
      expect(h.birthdayCalls, isEmpty);
      expect(h.fullCalls, isEmpty);
      expect(h.notifier.currentEndpoint, endpoint);
    }

    for (final endpoint in [_custom, _custom.copyWith(lightwalletdUrl: _us)]) {
      test(
        'trusts the exact configured URL even when it is a known public host: ${endpoint.lightwalletdUrl}',
        () async {
          final h = _Harness(endpoint: endpoint);
          h.readHeight = () async => BigInt.from(908431);
          expect(
            await h.notifier.getGiftCardBirthdayHeight(
              activationHeight: BigInt.from(3428143),
              scannedHeight: BigInt.from(3620254),
            ),
            BigInt.from(908431),
          );
          onlyCustom(h, endpoint);
        },
      );
    }

    test('does not subtract lookback or reuse an agreement cache', () async {
      final h = _Harness(endpoint: _custom, route: _torReady);
      var tip = 3620254;
      h.readHeight = () async => BigInt.from(tip++);
      expect(
        await h.notifier.getGiftCardBirthdayHeight(),
        BigInt.from(3620254),
      );
      expect(
        await h.notifier.getGiftCardBirthdayHeight(),
        BigInt.from(3620255),
      );
      onlyCustom(h, _custom, reads: 2);
    });

    for (final error in [
      TimeoutException('custom endpoint timed out'),
      StateError('network: unavailable'),
    ]) {
      test('propagates $error without fallback', () async {
        final h = _Harness(endpoint: _custom);
        h.readHeight = () async => throw error;
        await expectLater(
          h.notifier.getGiftCardBirthdayHeight(),
          throwsA(same(error)),
        );
        onlyCustom(h, _custom);
      });
    }

    for (final invalid in [
      BigInt.zero,
      -BigInt.one,
      BigInt.from(0x100000000),
    ]) {
      test('retains basic birthday range validation for $invalid', () async {
        final h = _Harness(endpoint: _custom);
        h.readHeight = () async => invalid;
        await expectLater(
          h.notifier.getGiftCardBirthdayHeight(),
          throwsStateError,
        );
        onlyCustom(h, _custom);
      });
    }

    for (final revoke in ['lock', 'route', 'preference']) {
      test('$revoke aborts the pinned read without retargeting it', () async {
        final h = _Harness(endpoint: _custom);
        final pending = Completer<BigInt>();
        h.readHeight = () => pending.future;
        final result = h.notifier.getGiftCardBirthdayHeight();
        final rejected = expectLater(result, throwsStateError);
        await _flush();
        switch (revoke) {
          case 'lock':
            h.security.publish(
              const AppSecurityState(
                isPasswordConfigured: true,
                isUnlocked: false,
              ),
            );
          case 'route':
            h.privacy.publish(_torReady);
          default:
            h.endpoint.publish(defaultRpcEndpointConfig('main'));
        }
        await rejected;
        pending.complete(BigInt.from(3620254));
        await _flush();
        expect(h.heightReads, [(_custom.normalizedLightwalletdUrl, 'main')]);
        expect(h.calls, isEmpty);
        expect(h.birthdayCalls, isEmpty);
        expect(h.fullCalls, isEmpty);
      });
    }
  });

  test('custom and manual selections never start automatic probes', () async {
    for (final endpoint in [
      _custom,
      const RpcEndpointConfig(
        networkName: 'main',
        lightwalletdUrl: _eu,
        presetId: 'eu-zec-stardust',
      ),
    ]) {
      final harness = _Harness(endpoint: endpoint);
      expect(await harness.notifier.ensureReady(), endpoint);
      expect(harness.calls, isEmpty);
    }
  });

  test(
    'selects a fast healthy server without changing automatic intent',
    () async {
      final harness = _Harness()
        ..respond = (_) async => [_sample(_eu, 400), _sample(_kr, 50)];
      final selected = await harness.notifier.ensureReady();
      expect(selected.lightwalletdUrl, _kr);
      expect(
        harness.container.read(rpcEndpointFailoverProvider).automaticReady,
        isTrue,
      );
      expect(
        isAutomaticRpcEndpointConfig(
          harness.container.read(rpcEndpointProvider),
        ),
        isTrue,
      );
      expect(
        harness.calls.single.maxConcurrency,
        harness.calls.single.urls.length,
      );
      expect(
        harness.calls.single.totalTimeout,
        allOf(
          greaterThan(Duration.zero),
          lessThanOrEqualTo(const Duration(seconds: 6)),
        ),
      );
      await _flush();
      expect(
        harness.store.values[('main', false)]?.presetId,
        'kr-zec-stardust',
      );
      expect(
        harness.container.read(rpcEndpointFailoverProvider).lastEvent,
        isNull,
      );
    },
  );

  test('every automatic candidate starts in one wave', () async {
    final harness = _Harness()
      ..respond = (call) async => [
        for (var i = 0; i < call.urls.length; i++)
          _sample(call.urls[i], i == call.urls.length - 1 ? 20 : 200),
      ];
    final selected = await harness.notifier.ensureReady();
    final call = harness.calls.single;
    expect(call.urls, hasLength(13));
    expect(call.maxConcurrency, call.urls.length);
    expect(selected.lightwalletdUrl, call.urls.last);
  });

  group('switch threshold', () {
    _Harness fastRecheck() => _Harness(
      settings: const AutomaticRpcEndpointSettings(
        recheckInterval: Duration(minutes: 1),
        minimumResidence: Duration.zero,
      ),
    );

    String current(_Harness h) =>
        h.container.read(rpcEndpointFailoverProvider).current.lightwalletdUrl;

    test('a candidate a quarter faster replaces a healthy server', () async {
      final harness = fastRecheck()
        ..respond = (_) async => [_sample(_eu, 200), _sample(_kr, 400)];
      expect((await harness.notifier.ensureReady()).lightwalletdUrl, _eu);
      harness.respond = (_) async => [_sample(_eu, 200), _sample(_kr, 150)];
      harness.now = harness.now.add(const Duration(minutes: 2));
      await harness.notifier.ensureReady();
      await _flush();
      expect(current(harness), _kr);
    });

    test('a candidate inside the noise floor keeps the server', () async {
      final harness = fastRecheck()
        ..respond = (_) async => [_sample(_eu, 100), _sample(_kr, 400)];
      expect((await harness.notifier.ensureReady()).lightwalletdUrl, _eu);
      harness.respond = (_) async => [_sample(_eu, 100), _sample(_kr, 75)];
      harness.now = harness.now.add(const Duration(minutes: 2));
      await harness.notifier.ensureReady();
      await _flush();
      expect(current(harness), _eu);
    });

    test('the old threshold would have kept the slower server', () async {
      final harness = _Harness(
        settings: const AutomaticRpcEndpointSettings(
          recheckInterval: Duration(minutes: 1),
          minimumResidence: Duration.zero,
          directSwitchMargin: Duration(milliseconds: 150),
          directSwitchRatio: 0.7,
        ),
      )..respond = (_) async => [_sample(_eu, 200), _sample(_kr, 400)];
      expect((await harness.notifier.ensureReady()).lightwalletdUrl, _eu);
      harness.respond = (_) async => [_sample(_eu, 200), _sample(_kr, 150)];
      harness.now = harness.now.add(const Duration(minutes: 2));
      await harness.notifier.ensureReady();
      await _flush();
      expect(current(harness), _eu);
    });

    test('Tor keeps the wide threshold', () {
      const settings = AutomaticRpcEndpointSettings();
      expect(settings.directSwitchMargin, const Duration(milliseconds: 40));
      expect(settings.directSwitchRatio, 0.8);
      expect(settings.torSwitchMargin, const Duration(milliseconds: 150));
      expect(settings.torSwitchRatio, 0.7);
    });
  });

  for (final invalid in [0, -1, 0x100000000]) {
    test(
      'selection rejects malformed fast height $invalid and uses a valid peer',
      () async {
        final h = _Harness()
          ..respond = (_) async => [
            _sample(_eu, 1, invalid),
            _sample(_kr, 500, 100),
          ];
        expect((await h.notifier.ensureReady()).lightwalletdUrl, _kr);
        expect(await h.notifier.getLatestBlockHeight(), BigInt.from(100));
        expect(
          h.container.read(rpcEndpointFailoverProvider).lastObservedHeight,
          BigInt.from(100),
        );
        expect(h.store.values[('main', false)]?.presetId, 'kr-zec-stardust');
      },
    );

    test(
      'no malformed height $invalid is published when all candidates are invalid',
      () async {
        final h = _Harness()..respond = (_) async => [_sample(_eu, 1, invalid)];
        await expectLater(h.notifier.ensureReady(), throwsStateError);
        expect(
          h.container.read(rpcEndpointFailoverProvider).automaticReady,
          isFalse,
        );
        expect(h.store.values, isEmpty);
      },
    );
  }

  for (final height in [1, 0xffffffff]) {
    test('selection accepts positive u32 boundary $height', () async {
      final h = _Harness()..respond = (_) async => [_sample(_eu, 1, height)];
      expect(await h.notifier.getLatestBlockHeight(), BigInt.from(height));
    });
  }

  test(
    'ordinary automatic height read recovers from a malformed current server',
    () async {
      final h = _Harness();
      await h.notifier
          .getLatestBlockHeight(); // Consume the selection observation.
      h.readHeight = () async => BigInt.from(0x100000000);
      h.respond = (call) async => [
        if (call.urls.contains(_kr)) _sample(_kr, 200, 101),
      ];
      expect(await h.notifier.getLatestBlockHeight(), BigInt.from(101));
      expect(h.notifier.currentEndpoint.lightwalletdUrl, _kr);
      expect(h.calls.last.urls, isNot(contains(_eu)));
    },
  );

  test('concurrent callers share a single selection', () async {
    final response = Completer<List<RpcEndpointCandidateSample>>();
    final harness = _Harness()..respond = (_) => response.future;
    final first = harness.notifier.ensureReady();
    final second = harness.notifier.ensureReady();
    await _flush();
    expect(harness.calls, hasLength(1));
    response.complete([_sample(_eu), _sample(_kr, 300)]);
    expect((await first).lightwalletdUrl, _eu);
    expect((await second).lightwalletdUrl, _eu);
  });

  test(
    'recent cache gets a bounded head start and is not replaced by the US primary',
    () async {
      final harness = _Harness();
      harness.store.values[('main', false)] = AutomaticRpcEndpointCache(
        presetId: 'eu-zec-stardust',
        observedAt: harness.now,
      );
      await harness.notifier.ensureReady();
      expect(harness.calls.first.urls, [_eu]);
      expect(
        harness.calls.first.totalTimeout,
        const Duration(milliseconds: 750),
      );
      await _flush();
      expect(
        harness.container
            .read(rpcEndpointFailoverProvider)
            .automaticProvisional,
        isFalse,
      );
      harness.now = harness.now.add(const Duration(minutes: 2));
      expect(await harness.notifier.maybeProbePrimary(force: true), isFalse);
      expect((await harness.notifier.ensureReady()).lightwalletdUrl, _eu);
      expect(harness.calls, hasLength(2));
    },
  );

  test(
    'expired and failed caches do not block the normal candidate race',
    () async {
      final harness = _Harness();
      harness.store.values[('main', false)] = AutomaticRpcEndpointCache(
        presetId: 'eu-zec-stardust',
        observedAt: harness.now.subtract(const Duration(days: 1)),
      );
      await harness.notifier.ensureReady();
      expect(harness.calls.single.urls.length, greaterThan(1));
      final broken = _Harness(store: _Store()..fail = true);
      expect((await broken.notifier.ensureReady()).lightwalletdUrl, _eu);
      await _flush();
    },
  );

  test('a failed cached server falls through to other regions', () async {
    final harness = _Harness();
    harness.store.values[('main', false)] = AutomaticRpcEndpointCache(
      presetId: 'eu-zec-stardust',
      observedAt: harness.now,
    );
    harness.respond = (call) async =>
        call.urls.length == 1 ? [] : [_sample(_kr), _sample(_us, 300)];
    expect((await harness.notifier.ensureReady()).lightwalletdUrl, _kr);
    expect(harness.calls, hasLength(2));
    expect(
      harness.calls.last.totalTimeout,
      lessThanOrEqualTo(const Duration(seconds: 6)),
    );
  });

  test(
    'all-server failure backs off rather than continuously probing',
    () async {
      final harness = _Harness()..respond = (_) async => [];
      await expectLater(harness.notifier.ensureReady(), throwsStateError);
      await expectLater(harness.notifier.ensureReady(), throwsStateError);
      expect(harness.calls, hasLength(1));
      harness.now = harness.now.add(const Duration(seconds: 5));
      await expectLater(harness.notifier.ensureReady(), throwsStateError);
      expect(harness.calls, hasLength(2));
      harness.now = harness.now.add(const Duration(seconds: 9));
      await expectLater(harness.notifier.ensureReady(), throwsStateError);
      expect(harness.calls, hasLength(2));
      harness.now = harness.now.add(const Duration(seconds: 1));
      await expectLater(harness.notifier.ensureReady(), throwsStateError);
      expect(harness.calls, hasLength(3));
    },
  );

  test(
    'transport failure excludes the failed server from recovery probes',
    () async {
      final harness = _Harness();
      final original = await harness.notifier.ensureReady();
      harness.respond = (call) async => [
        if (call.urls.contains(_kr)) _sample(_kr),
        if (call.urls.contains(_eu)) _sample(_eu, 500),
        if (call.urls.contains(_us)) _sample(_us, 500),
      ];
      expect(
        await harness.notifier.switchToFallbackFor(
          StateError('network: connection reset'),
          endpoint: original,
          operation: 'test read',
        ),
        isTrue,
      );
      expect(harness.calls.last.urls, isNot(contains(_eu)));
      expect(
        harness.container
            .read(rpcEndpointFailoverProvider)
            .current
            .lightwalletdUrl,
        _kr,
      );
      expect(
        isAutomaticRpcEndpointConfig(
          harness.container.read(rpcEndpointProvider),
        ),
        isTrue,
      );
    },
  );

  test('late selection cannot overwrite a new manual preference', () async {
    final response = Completer<List<RpcEndpointCandidateSample>>();
    final harness = _Harness()..respond = (_) => response.future;
    final pending = expectLater(
      harness.notifier.ensureReady(),
      throwsStateError,
    );
    await _flush();
    harness.endpoint.publish(_custom);
    expect(
      harness.container.read(rpcEndpointFailoverProvider).current,
      _custom,
    );
    response.complete([_sample(_eu)]);
    await pending;
    await _flush();
    expect(harness.store.writes, isEmpty);
    expect(harness.cancelled, hasLength(1));
    expect(
      harness.container.read(rpcEndpointFailoverProvider).current,
      _custom,
    );
  });

  test(
    'locking cancels an in-flight race and prevents late cache writes',
    () async {
      final response = Completer<List<RpcEndpointCandidateSample>>();
      final harness = _Harness()..respond = (_) => response.future;
      final pending = expectLater(
        harness.notifier.ensureReady(),
        throwsStateError,
      );
      await _flush();
      harness.security.publish(
        const AppSecurityState(isPasswordConfigured: true, isUnlocked: false),
      );
      await _flush();
      response.complete([_sample(_eu)]);
      await pending;
      expect(harness.cancelled, hasLength(1));
      expect(harness.store.writes, isEmpty);
      expect(
        harness.container.read(rpcEndpointFailoverProvider).automaticReady,
        isFalse,
      );
      await expectLater(harness.notifier.ensureReady(), throwsStateError);
      expect(harness.calls, hasLength(1));
    },
  );

  test(
    'reset drains accepted cache writes and rejects an old race result',
    () async {
      final response = Completer<List<RpcEndpointCandidateSample>>();
      final harness = _Harness()..respond = (_) => response.future;
      final pending = expectLater(
        harness.notifier.ensureReady(),
        throwsStateError,
      );
      await _flush();
      await harness.notifier.clearAutomaticSelectionCache();
      response.complete([_sample(_eu)]);
      await pending;
      await _flush();
      expect(harness.store.clears, 1);
      expect(harness.store.values, isEmpty);
      expect(harness.store.writes, isEmpty);
    },
  );

  test(
    'reset waits for an accepted cache write before deleting history',
    () async {
      final release = Completer<void>();
      final harness = _Harness(store: _Store()..beforeWrite = release.future);
      await harness.notifier.ensureReady();
      await _flush();
      var cleared = false;
      final clearing = harness.notifier.clearAutomaticSelectionCache().then(
        (_) => cleared = true,
      );
      await _flush();
      expect(cleared, isFalse);
      release.complete();
      await clearing;
      expect(harness.store.writes, hasLength(1));
      expect(harness.store.clears, 1);
      expect(harness.store.values, isEmpty);
    },
  );

  test('Tor readiness is separate from the probe budget and cache', () async {
    final harness = _Harness(
      route: const NetworkPrivacyState(
        torEnabled: true,
        status: NetworkPrivacyConnectionStatus.connecting,
      ),
    );
    harness.store.values[('main', true)] = AutomaticRpcEndpointCache(
      presetId: 'kr-zec-stardust',
      observedAt: harness.now,
    );
    harness.respond = (call) async => [
      if (call.urls.contains(_kr)) _sample(_kr),
      if (call.urls.contains(_eu)) _sample(_eu, 500),
      if (call.urls.contains(_us)) _sample(_us, 500),
    ];
    final pending = harness.notifier.ensureReady();
    await _flush();
    expect(harness.calls, isEmpty);
    harness.privacy.publish(_torReady);
    expect((await pending).lightwalletdUrl, _kr);
    expect(harness.calls.single.urls, [_kr]);
    expect(harness.calls.single.maxConcurrency, 2);
    expect(harness.store.reads, [('main', true)]);
  });

  test('blocked Tor never falls back to a direct probe', () async {
    final harness = _Harness(
      route: const NetworkPrivacyState(
        torEnabled: true,
        status: NetworkPrivacyConnectionStatus.failed,
      ),
    );
    await expectLater(harness.notifier.ensureReady(), throwsStateError);
    expect(harness.calls, isEmpty);
  });

  for (final phase in ['before selection', 'route wait', 'candidate probe']) {
    test('retained Tor failure remains retryable $phase', () async {
      final harness = _Harness(
        route: phase == 'before selection'
            ? const NetworkPrivacyState(
                torEnabled: true,
                status: NetworkPrivacyConnectionStatus.failed,
              )
            : phase == 'route wait'
            ? const NetworkPrivacyState(
                torEnabled: true,
                status: NetworkPrivacyConnectionStatus.connecting,
              )
            : _torReady,
      );
      final response = Completer<List<RpcEndpointCandidateSample>>();
      harness.respond = (_) => response.future;
      final result = harness.notifier.ensureReady().then<Object>(
        (_) => throw TestFailure('Expected failed Tor selection'),
        onError: (Object error, StackTrace _) => error,
      );
      await _flush();
      if (phase != 'before selection') {
        harness.privacy.publish(
          const NetworkPrivacyState(
            torEnabled: true,
            status: NetworkPrivacyConnectionStatus.failed,
          ),
        );
      }
      final failure = classifySyncFailure(await result);
      expect(failure.kind, SyncFailureKind.torUnavailable);
      expect(failure.retriesTorRoute, isTrue);
      expect(harness.calls, hasLength(phase == 'candidate probe' ? 1 : 0));
      expect(harness.store.writes, isEmpty);
      if (phase == 'candidate probe') {
        expect(harness.cancelled, hasLength(1));
        response.complete([_sample(_kr)]);
        await _flush();
        expect(harness.store.writes, isEmpty);
        expect(
          harness.container.read(rpcEndpointFailoverProvider).automaticReady,
          isFalse,
        );
      }
    });
  }

  test(
    'lock cancellation stays ordinary when Tor subsequently fails',
    () async {
      final harness = _Harness(route: _torReady);
      final response = Completer<List<RpcEndpointCandidateSample>>();
      harness.respond = (_) => response.future;
      final result = harness.notifier.ensureReady().then<Object>(
        (_) => throw TestFailure('Expected lock cancellation'),
        onError: (Object error, StackTrace _) => error,
      );
      await _flush();
      harness.security.publish(
        const AppSecurityState(isPasswordConfigured: true, isUnlocked: false),
      );
      harness.privacy.publish(
        const NetworkPrivacyState(
          torEnabled: true,
          status: NetworkPrivacyConnectionStatus.failed,
        ),
      );
      expect(classifySyncFailure(await result).retriesTorRoute, isFalse);
      response.complete([_sample(_kr)]);
      await _flush();
      expect(harness.store.writes, isEmpty);
    },
  );

  for (final route in const [
    NetworkPrivacyState(
      torEnabled: true,
      targetTorEnabled: false,
      status: NetworkPrivacyConnectionStatus.failed,
    ),
    NetworkPrivacyState(
      torEnabled: false,
      targetTorEnabled: true,
      status: NetworkPrivacyConnectionStatus.failed,
    ),
  ]) {
    test(
      'failed toggle without retained Tor does not request bootstrap: ${route.torEnabled}',
      () async {
        final harness = _Harness(route: route);
        final error = await harness.notifier.ensureReady().then<Object>(
          (_) => throw TestFailure('Expected a blocked route'),
          onError: (Object error, StackTrace _) => error,
        );
        expect(classifySyncFailure(error).retriesTorRoute, isFalse);
        expect(harness.calls, isEmpty);
      },
    );
  }

  test('turning Tor off while waiting remains ordinary cancellation', () async {
    final harness = _Harness(
      route: const NetworkPrivacyState(
        torEnabled: true,
        status: NetworkPrivacyConnectionStatus.connecting,
      ),
    );
    final result = harness.notifier.ensureReady().then<Object>(
      (_) => throw TestFailure('Expected route-change cancellation'),
      onError: (Object error, StackTrace _) => error,
    );
    await _flush();
    harness.privacy.publish(const NetworkPrivacyState.off());
    expect(classifySyncFailure(await result).retriesTorRoute, isFalse);
    expect(harness.calls, isEmpty);
  });

  test(
    'a new route can recover immediately from direct offline backoff',
    () async {
      final harness = _Harness()..respond = (_) async => [];
      await expectLater(harness.notifier.ensureReady(), throwsStateError);
      harness.privacy.publish(_torReady);
      await _flush();
      harness.respond = (call) async => [
        if (call.urls.contains(_kr)) _sample(_kr),
        if (call.urls.contains(_eu)) _sample(_eu, 500),
        if (call.urls.contains(_us)) _sample(_us, 500),
      ];
      expect((await harness.notifier.ensureReady()).lightwalletdUrl, _kr);
      expect(harness.calls.last.maxConcurrency, 2);
    },
  );

  test('direct and Tor cache entries never select each other', () async {
    final harness = _Harness(route: _torReady);
    harness.store.values[('main', false)] = AutomaticRpcEndpointCache(
      presetId: 'eu-zec-stardust',
      observedAt: harness.now,
    );
    harness.store.values[('main', true)] = AutomaticRpcEndpointCache(
      presetId: 'kr-zec-stardust',
      observedAt: harness.now,
    );
    harness.respond = (call) async => call.urls.length == 1
        ? [_sample(call.urls.single)]
        : [
            if (call.urls.contains(_eu)) _sample(_eu, 500),
            if (call.urls.contains(_kr)) _sample(_kr, 500),
          ];
    expect((await harness.notifier.ensureReady()).lightwalletdUrl, _kr);
    harness.privacy.publish(const NetworkPrivacyState.off());
    await _flush();
    expect((await harness.notifier.ensureReady()).lightwalletdUrl, _eu);
    expect(harness.store.reads, [('main', true), ('main', false)]);
  });

  test(
    'periodic rechecks require material improvement to replace a healthy server',
    () async {
      final harness = _Harness()
        ..respond = (_) async => [_sample(_eu, 1000), _sample(_kr, 1500)];
      await harness.notifier.ensureReady();
      harness.now = harness.now.add(const Duration(minutes: 16));
      harness.respond = (_) async => [_sample(_eu, 1000), _sample(_kr, 900)];
      expect((await harness.notifier.ensureReady()).lightwalletdUrl, _eu);
      await _flush();
      expect(
        harness.container
            .read(rpcEndpointFailoverProvider)
            .current
            .lightwalletdUrl,
        _eu,
      );
      harness.now = harness.now.add(const Duration(minutes: 16));
      harness.respond = (_) async => [_sample(_eu, 1000), _sample(_kr, 500)];
      expect((await harness.notifier.ensureReady()).lightwalletdUrl, _eu);
      await _flush();
      expect(
        harness.container
            .read(rpcEndpointFailoverProvider)
            .current
            .lightwalletdUrl,
        _kr,
      );
      expect(harness.calls, hasLength(3));
    },
  );

  test(
    'minimum residence prevents rapid switching between fast servers',
    () async {
      final harness = _Harness(
        settings: const AutomaticRpcEndpointSettings(
          recheckInterval: Duration(minutes: 2),
          minimumResidence: Duration(minutes: 5),
        ),
      )..respond = (_) async => [_sample(_eu, 1000), _sample(_kr, 1500)];
      await harness.notifier.ensureReady();
      harness.respond = (_) async => [_sample(_eu, 1000), _sample(_kr, 100)];
      harness.now = harness.now.add(const Duration(minutes: 3));
      expect((await harness.notifier.ensureReady()).lightwalletdUrl, _eu);
      await _flush();
      expect(
        harness.container
            .read(rpcEndpointFailoverProvider)
            .current
            .lightwalletdUrl,
        _eu,
      );
      harness.now = harness.now.add(const Duration(minutes: 3));
      expect((await harness.notifier.ensureReady()).lightwalletdUrl, _eu);
      await _flush();
      expect(
        harness.container
            .read(rpcEndpointFailoverProvider)
            .current
            .lightwalletdUrl,
        _kr,
      );
    },
  );

  test(
    'periodic recheck does not hold an operation on a ready server',
    () async {
      final harness = _Harness()
        ..respond = (_) async => [_sample(_eu, 1000), _sample(_kr, 1500)];
      await harness.notifier.ensureReady();
      harness.now = harness.now.add(const Duration(minutes: 16));
      final response = Completer<List<RpcEndpointCandidateSample>>();
      harness.respond = (_) => response.future;
      expect(
        (await harness.notifier.ensureReady().timeout(
          const Duration(milliseconds: 100),
        )).lightwalletdUrl,
        _eu,
      );
      await _flush();
      expect(harness.calls, hasLength(2));
      expect(
        harness.container
            .read(rpcEndpointFailoverProvider)
            .current
            .lightwalletdUrl,
        _eu,
      );
      response.complete([_sample(_eu, 1000), _sample(_kr, 100)]);
      await _flush();
      expect(
        harness.container
            .read(rpcEndpointFailoverProvider)
            .current
            .lightwalletdUrl,
        _kr,
      );
    },
  );

  for (final fail in [false, true]) {
    test(
      'late ${fail ? 'failed' : 'successful'} tip completion after lock cannot restart probes',
      () async {
        final harness = _Harness();
        await harness.notifier.ensureReady();
        // Consume the one-use live tip returned by candidate selection before
        // gating the ordinary network read whose late completion is tested.
        expect(await harness.notifier.getLatestBlockHeight(), BigInt.from(100));
        final height = Completer<BigInt>();
        harness.readHeight = () => height.future;
        final pending = harness.notifier.getLatestBlockHeight();
        final failed = fail ? expectLater(pending, throwsStateError) : null;
        await _flush();
        harness.security.publish(
          const AppSecurityState(isPasswordConfigured: true, isUnlocked: false),
        );
        await _flush();
        if (fail) {
          height.completeError(StateError('network: connection reset'));
          await failed;
        } else {
          height.complete(BigInt.from(100));
          expect(await pending, BigInt.from(100));
        }
        await _flush();
        expect(harness.calls, hasLength(1));
        expect(
          harness.container.read(rpcEndpointFailoverProvider).automaticReady,
          isTrue,
        );
      },
    );
  }

  test('Dart wall budget cancels a probe that never returns', () async {
    final response = Completer<List<RpcEndpointCandidateSample>>();
    final harness = _Harness(
      settings: const AutomaticRpcEndpointSettings(
        directBudget: Duration(milliseconds: 30),
        directProbeTimeout: Duration(milliseconds: 30),
      ),
    )..respond = (_) => response.future;
    await expectLater(
      harness.notifier.ensureReady().timeout(const Duration(seconds: 2)),
      throwsA(isA<TimeoutException>()),
    );
    expect(harness.calls, hasLength(1));
    expect(harness.cancelled, hasLength(1));
    expect(
      harness.container.read(rpcEndpointFailoverProvider).automaticReady,
      isFalse,
    );
    response.complete([_sample(_eu)]);
    await _flush();
    expect(harness.store.writes, isEmpty);
    expect(
      harness.container.read(rpcEndpointFailoverProvider).automaticReady,
      isFalse,
    );
  });

  test(
    'nested pause blocks selection throughout reset cache drain and clearing',
    () async {
      final release = Completer<void>();
      final harness = _Harness(store: _Store()..beforeWrite = release.future);
      await harness.notifier.ensureReady();
      await _flush();
      harness.notifier.pauseAutomaticSelection();
      harness.notifier.pauseAutomaticSelection();
      var cleared = false;
      final clearing = harness.notifier.clearAutomaticSelectionCache().then(
        (_) => cleared = true,
      );
      await _flush();
      expect(cleared, isFalse);
      await expectLater(harness.notifier.ensureReady(), throwsStateError);
      harness.notifier.resumeAutomaticSelection();
      await expectLater(harness.notifier.ensureReady(), throwsStateError);
      expect(harness.calls, hasLength(1));
      release.complete();
      await clearing;
      expect(harness.store.values, isEmpty);
      await expectLater(harness.notifier.ensureReady(), throwsStateError);
      harness.notifier.resumeAutomaticSelection();
      expect((await harness.notifier.ensureReady()).lightwalletdUrl, _eu);
      expect(harness.calls, hasLength(2));
    },
  );

  test(
    'forced slow-height recovery supersedes an ordinary pending recheck',
    () async {
      final harness = _Harness(
        settings: const AutomaticRpcEndpointSettings(
          recheckInterval: Duration(minutes: 1),
          minimumResidence: Duration.zero,
        ),
      );
      await harness.notifier.ensureReady();
      final ordinary = Completer<List<RpcEndpointCandidateSample>>();
      harness.respond = (_) => harness.calls.length == 2
          ? ordinary.future
          : Future.value([
              _sample(_eu, 1, 100),
              _sample(_kr, 100, 105),
              _sample(_us, 300, 105),
            ]);
      harness.now = harness.now.add(const Duration(minutes: 6));
      expect(await harness.notifier.getLatestBlockHeight(), BigInt.from(105));
      expect(harness.calls, hasLength(3));
      expect(harness.cancelled, hasLength(1));
      expect(
        harness.container
            .read(rpcEndpointFailoverProvider)
            .current
            .lightwalletdUrl,
        _kr,
      );
      ordinary.complete([_sample(_eu, 1, 100)]);
      await _flush();
      expect(
        harness.container
            .read(rpcEndpointFailoverProvider)
            .current
            .lightwalletdUrl,
        _kr,
      );
    },
  );

  test(
    'stale A failure retries on already selected B without another probe',
    () async {
      final harness = _Harness();
      await harness.notifier.ensureReady();
      final oldRequest = Completer<String>();
      final used = <String>[];
      final pending = harness.notifier.runWithEndpointFallback<String>(
        operation: 'overlapping read',
        action: (endpoint) {
          used.add(endpoint.lightwalletdUrl);
          return endpoint.lightwalletdUrl == _eu
              ? oldRequest.future
              : Future.value(endpoint.lightwalletdUrl);
        },
      );
      await _flush();
      expect(used, [_eu]);
      harness.now = harness.now.add(const Duration(minutes: 16));
      harness.respond = (_) async => [_sample(_eu, 1000), _sample(_kr, 100)];
      await harness.notifier.ensureReady();
      await _flush();
      expect(
        harness.container
            .read(rpcEndpointFailoverProvider)
            .current
            .lightwalletdUrl,
        _kr,
      );
      oldRequest.completeError(StateError('network: connection reset'));
      expect(await pending, _kr);
      expect(used, [_eu, _kr]);
      expect(harness.calls, hasLength(2));
      harness.endpoint.publish(_custom);
      harness.container.read(rpcEndpointFailoverProvider);
      expect(
        await harness.notifier.switchToFallbackFor(
          StateError('network: connection reset'),
          endpoint: const RpcEndpointConfig(
            networkName: 'main',
            lightwalletdUrl: _eu,
            presetId: 'eu-zec-stardust',
          ),
          operation: 'old operation after preference change',
        ),
        isFalse,
      );
      expect(harness.calls, hasLength(2));
    },
  );

  test(
    'isolated fast winner is replaced after two slower peers agree',
    () async {
      final firstPeer = Completer<List<RpcEndpointCandidateSample>>();
      final secondPeer = Completer<List<RpcEndpointCandidateSample>>();
      final harness = _Harness();
      harness.respond = (_) => switch (harness.calls.length) {
        1 => Future.value([_sample(_eu, 20, 100)]),
        2 => firstPeer.future,
        _ => secondPeer.future,
      };
      final initial = await harness.notifier.ensureReady().timeout(
        const Duration(milliseconds: 100),
      );
      expect(initial.lightwalletdUrl, _eu);
      await _flush();
      expect(
        harness.container
            .read(rpcEndpointFailoverProvider)
            .automaticProvisional,
        isTrue,
      );
      expect(harness.calls, hasLength(2));
      expect(harness.calls.last.urls, isNot(contains(_eu)));
      for (var i = 0; i < 3; i++) {
        await harness.notifier.ensureReady();
      }
      expect(harness.calls, hasLength(2));
      firstPeer.complete([_sample(_kr, 500, 110)]);
      await _flush();
      expect(harness.calls, hasLength(3));
      expect(harness.calls.last.urls, isNot(contains(_eu)));
      expect(harness.calls.last.urls, isNot(contains(_kr)));
      expect(
        harness.calls.last.totalTimeout,
        lessThanOrEqualTo(harness.calls[1].totalTimeout),
      );
      // This third host would lose every original 250ms comparison window to
      // both A and B. A distinct second round lets its response be observed.
      secondPeer.complete([_sample(_us, 1200, 110)]);
      await _flush();
      final state = harness.container.read(rpcEndpointFailoverProvider);
      expect(state.current.lightwalletdUrl, _kr);
      expect(state.automaticProvisional, isFalse);
      expect(state.lastObservedHeight, BigInt.from(110));
    },
  );

  test(
    'validation reaches a third peer beyond two conflicting faster hosts',
    () async {
      const fourth = 'https://eu.zec.rocks:443';
      final firstPeer = Completer<List<RpcEndpointCandidateSample>>();
      final secondPeer = Completer<List<RpcEndpointCandidateSample>>();
      final thirdPeer = Completer<List<RpcEndpointCandidateSample>>();
      final harness = _Harness();
      harness.respond = (_) => switch (harness.calls.length) {
        1 => Future.value([_sample(_eu, 20, 100)]),
        2 => firstPeer.future,
        3 => secondPeer.future,
        _ => thirdPeer.future,
      };
      expect((await harness.notifier.ensureReady()).lightwalletdUrl, _eu);
      await _flush();
      firstPeer.complete([_sample(_kr, 30, 150)]);
      await _flush();
      secondPeer.complete([_sample(_us, 500, 200)]);
      await _flush();
      expect(harness.calls, hasLength(4));
      expect(harness.calls.last.urls, isNot(contains(_eu)));
      expect(harness.calls.last.urls, isNot(contains(_kr)));
      expect(harness.calls.last.urls, isNot(contains(_us)));
      for (var i = 2; i < harness.calls.length; i++) {
        expect(
          harness.calls[i].urls.length,
          lessThan(harness.calls[i - 1].urls.length),
        );
        expect(
          harness.calls[i].totalTimeout,
          lessThanOrEqualTo(harness.calls[i - 1].totalTimeout),
        );
      }
      thirdPeer.complete([_sample(fourth, 1200, 200)]);
      await _flush();
      final state = harness.container.read(rpcEndpointFailoverProvider);
      expect(state.current.lightwalletdUrl, _us);
      expect(state.lastObservedHeight, BigInt.from(200));
      expect(state.automaticProvisional, isFalse);
    },
  );

  test(
    'conflicting singleton replies exhaust the finite peer pool once',
    () async {
      final harness = _Harness();
      harness.respond = (call) async => harness.calls.length == 1
          ? [_sample(_eu, 20, 100)]
          : [_sample(call.urls.first, 100, harness.calls.length * 100)];
      await harness.notifier.ensureReady();
      await _flush();
      final poolSize = automaticRpcEndpointCandidatesFor(
        defaultRpcEndpointConfig('main'),
      ).length;
      expect(harness.calls, hasLength(poolSize));
      final rounds = harness.calls.skip(1).toList();
      expect(
        rounds.map((call) => call.urls.length),
        List.generate(poolSize - 1, (i) => poolSize - 1 - i),
      );
      expect(
        harness.container
            .read(rpcEndpointFailoverProvider)
            .current
            .lightwalletdUrl,
        _eu,
      );
      expect(
        harness.container
            .read(rpcEndpointFailoverProvider)
            .automaticProvisional,
        isTrue,
      );
      await harness.notifier.ensureReady();
      await _flush();
      expect(harness.calls, hasLength(poolSize));
    },
  );

  test(
    'empty peer response ends validation without spinning or discarding current',
    () async {
      final harness = _Harness();
      harness.respond = (_) async =>
          harness.calls.length == 1 ? [_sample(_eu, 20, 100)] : [];
      await harness.notifier.ensureReady();
      await _flush();
      expect(harness.calls, hasLength(2));
      expect(
        harness.container
            .read(rpcEndpointFailoverProvider)
            .current
            .lightwalletdUrl,
        _eu,
      );
      expect(
        harness.container
            .read(rpcEndpointFailoverProvider)
            .automaticProvisional,
        isTrue,
      );
    },
  );

  test(
    'cached winner is also independently checked before freshness is trusted',
    () async {
      final peers = Completer<List<RpcEndpointCandidateSample>>();
      final harness = _Harness();
      harness.store.values[('main', false)] = AutomaticRpcEndpointCache(
        presetId: 'eu-zec-stardust',
        observedAt: harness.now,
      );
      harness.respond = (call) => call.urls.length == 1
          ? Future.value([_sample(_eu, 20, 100)])
          : peers.future;
      expect((await harness.notifier.ensureReady()).lightwalletdUrl, _eu);
      await _flush();
      expect(harness.calls.first.urls, [_eu]);
      expect(harness.calls.last.urls, isNot(contains(_eu)));
      expect(
        harness.container
            .read(rpcEndpointFailoverProvider)
            .automaticProvisional,
        isTrue,
      );
      peers.complete([_sample(_kr, 500, 110), _sample(_us, 900, 110)]);
      await _flush();
      expect(
        harness.container
            .read(rpcEndpointFailoverProvider)
            .current
            .lightwalletdUrl,
        _kr,
      );
      expect(
        harness.container
            .read(rpcEndpointFailoverProvider)
            .automaticProvisional,
        isFalse,
      );
    },
  );

  test(
    'one far-ahead peer cannot replace an independently confirmed current host',
    () async {
      final harness = _Harness();
      harness.respond = (_) async => switch (harness.calls.length) {
        1 => [_sample(_eu, 20, 100)],
        2 => [_sample(_kr, 1, 10000)],
        _ => [_sample(_us, 500, 100)],
      };
      await harness.notifier.ensureReady();
      await _flush();
      expect(harness.calls, hasLength(3));
      expect(
        harness.container
            .read(rpcEndpointFailoverProvider)
            .current
            .lightwalletdUrl,
        _eu,
      );
      expect(
        harness.container
            .read(rpcEndpointFailoverProvider)
            .automaticProvisional,
        isFalse,
      );
    },
  );

  test(
    'unresolved peer checks retry at one-minute cadence even while current tip advances',
    () async {
      final harness = _Harness();
      harness.respond = (_) async =>
          harness.calls.length == 1 ? [_sample(_eu, 20, 100)] : [];
      await harness.notifier.ensureReady();
      await _flush();
      expect(harness.calls, hasLength(2));
      expect(
        harness.container
            .read(rpcEndpointFailoverProvider)
            .automaticProvisional,
        isTrue,
      );
      harness.readHeight = () async => BigInt.from(101);
      harness.now = harness.now.add(const Duration(seconds: 30));
      expect(await harness.notifier.getLatestBlockHeight(), BigInt.from(101));
      expect(harness.calls, hasLength(2));
      harness.now = harness.now.add(const Duration(seconds: 30));
      final peers = Completer<List<RpcEndpointCandidateSample>>();
      harness.respond = (_) => peers.future;
      harness.readHeight = () async => BigInt.from(102);
      expect(await harness.notifier.getLatestBlockHeight(), BigInt.from(102));
      await _flush();
      expect(harness.calls, hasLength(3));
      peers.complete([_sample(_kr, 500, 110), _sample(_us, 900, 110)]);
      await _flush();
      expect(
        harness.container
            .read(rpcEndpointFailoverProvider)
            .current
            .lightwalletdUrl,
        _kr,
      );
      expect(
        harness.container
            .read(rpcEndpointFailoverProvider)
            .automaticProvisional,
        isFalse,
      );
    },
  );

  for (final reset in [false, true]) {
    test(
      '${reset ? 'reset' : 'lock'} cancels independent peer validation and late cache writes',
      () async {
        final peers = Completer<List<RpcEndpointCandidateSample>>();
        final harness = _Harness();
        harness.respond = (_) => harness.calls.length == 1
            ? Future.value([_sample(_eu, 20, 100)])
            : peers.future;
        await harness.notifier.ensureReady();
        await _flush();
        expect(harness.calls, hasLength(2));
        final writes = harness.store.writes.length;
        if (reset) {
          harness.notifier.pauseAutomaticSelection();
          await harness.notifier.clearAutomaticSelectionCache();
        } else {
          harness.security.publish(
            const AppSecurityState(
              isPasswordConfigured: true,
              isUnlocked: false,
            ),
          );
        }
        await _flush();
        expect(harness.cancelled, hasLength(1));
        peers.complete([_sample(_kr, 500, 110), _sample(_us, 900, 110)]);
        await _flush();
        expect(
          harness.container.read(rpcEndpointFailoverProvider).automaticReady,
          isFalse,
        );
        expect(
          harness.container
              .read(rpcEndpointFailoverProvider)
              .current
              .lightwalletdUrl,
          _eu,
        );
        expect(harness.store.writes.length, writes);
        if (reset) expect(harness.store.values, isEmpty);
      },
    );
  }

  test(
    'forced failure recovery supersedes validation even with the same exclusion',
    () async {
      final peers = Completer<List<RpcEndpointCandidateSample>>();
      final harness = _Harness();
      harness.respond = (_) => switch (harness.calls.length) {
        1 => Future.value([_sample(_eu, 20, 100)]),
        2 => peers.future,
        _ => Future.value([_sample(_kr, 500, 110), _sample(_us, 900, 110)]),
      };
      final initial = await harness.notifier.ensureReady();
      await _flush();
      expect(harness.calls, hasLength(2));
      expect(
        await harness.notifier.switchToFallbackFor(
          StateError('network: connection reset'),
          endpoint: initial,
          operation: 'failed current read',
        ),
        isTrue,
      );
      expect(harness.calls, hasLength(3));
      expect(harness.cancelled, hasLength(1));
      expect(
        harness.container
            .read(rpcEndpointFailoverProvider)
            .current
            .lightwalletdUrl,
        _kr,
      );
      peers.complete([_sample(_us, 1, 100)]);
      await _flush();
      expect(
        harness.container
            .read(rpcEndpointFailoverProvider)
            .current
            .lightwalletdUrl,
        _kr,
      );
    },
  );

  test(
    'height ranking excludes stale servers and a lone implausible high outlier',
    () {
      final ranked = rankAutomaticRpcEndpointSamples([
        _sample(_eu, 100, 100),
        _sample(_kr, 200, 101),
        _sample('https://outlier.example', 1, 10000),
        _sample('https://stale.example', 2, 50),
      ]);
      expect(ranked.map((s) => s.url), [_eu, _kr]);
      final dense = rankAutomaticRpcEndpointSamples([
        _sample(_eu, 100, 100),
        _sample(_kr, 200, 100),
        _sample('https://ahead.example', 2, 103),
        _sample('https://outlier.example', 1, 10000),
      ]);
      expect(dense.map((s) => s.url), [_eu, _kr]);
      expect(
        rankAutomaticRpcEndpointSamples([
          _sample(_eu),
        ], minimumHeight: BigInt.from(101)),
        isEmpty,
      );
    },
  );

  test(
    'cold selection compares the full pool only after sync starts',
    () async {
      final full = Completer<List<RpcEndpointCandidateSample>>();
      final harness = _Harness()
        ..respond = (_) async => [_sample(_eu, 1000), _sample(_kr, 1500)];
      harness.fullRespond = (_) => full.future;
      final selected = await harness.notifier.ensureReady();
      expect(selected.lightwalletdUrl, _eu);
      expect(harness.fullCalls, isEmpty);
      harness.notifier.startInitialComparisonAfterSyncStart();
      await _flush();
      expect(harness.fullCalls, hasLength(1));
      expect(harness.fullCalls.single.urls, hasLength(13));
      expect(
        harness.fullCalls.single.maxConcurrency,
        harness.fullCalls.single.urls.length,
      );
      expect(harness.fullCalls.single.totalTimeout, const Duration(seconds: 4));
      // The foreground operation is independent of the complete-pool future.
      expect((await harness.notifier.ensureReady()).lightwalletdUrl, _eu);
      const tail = 'https://sa.zec.rocks:443';
      full.complete([
        _sample(_eu, 1000),
        _sample(_kr, 1500),
        _sample(tail, 400),
      ]);
      await _flush();
      expect(harness.notifier.currentEndpoint.lightwalletdUrl, _eu);
      expect(harness.store.values[('main', false)]?.presetId, 'sa-zec-rocks');
      // Ordinary success must not overwrite the deferred recommendation.
      harness.now = harness.now.add(const Duration(minutes: 2));
      await harness.notifier.getLatestBlockHeight();
      await _flush();
      expect(harness.store.values[('main', false)]?.presetId, 'sa-zec-rocks');
      harness.notifier.applyPendingInitialComparison();
      expect(harness.notifier.currentEndpoint.lightwalletdUrl, tail);
      harness.notifier.startInitialComparisonAfterSyncStart();
      await _flush();
      expect(harness.fullCalls, hasLength(1));
    },
  );

  test('Tor complete comparison reserves all seven timeout waves', () async {
    final harness = _Harness(route: _torReady)
      ..respond = (_) async => [_sample(_eu, 1000), _sample(_kr, 1500)];
    await harness.notifier.ensureReady();
    harness.notifier.startInitialComparisonAfterSyncStart();
    await _flush();
    expect(harness.fullCalls.single.maxConcurrency, 2);
    expect(harness.fullCalls.single.probeTimeout, const Duration(seconds: 8));
    expect(harness.fullCalls.single.totalTimeout, const Duration(seconds: 57));
  });

  test('a restart reuses the completed comparison recommendation', () async {
    final harness = _Harness()
      ..respond = (_) async => [_sample(_eu, 1000), _sample(_kr, 1500)];
    harness.fullRespond = (_) async => [_sample(_eu, 1000), _sample(_kr, 100)];
    await harness.notifier.ensureReady();
    harness.notifier.startInitialComparisonAfterSyncStart();
    await _flush();
    expect(harness.notifier.currentEndpoint.lightwalletdUrl, _eu);
    final restarted = _Harness(
      store: harness.store,
      warmRead:
          ({required endpoint, required selectionId, required timeout}) async =>
              _sample(endpoint.lightwalletdUrl),
    );
    expect((await restarted.notifier.ensureReady()).lightwalletdUrl, _kr);
    restarted.notifier.startInitialComparisonAfterSyncStart();
    await _flush();
    expect(restarted.calls, isEmpty);
    expect(restarted.fullCalls, isEmpty);
  });

  test(
    'uncorroborated cache survives only as a hint until peers confirm',
    () async {
      final first = _Harness();
      first.respond = (call) async =>
          call.urls.contains(_eu) ? [_sample(_eu)] : [];
      await first.notifier.ensureReady();
      await _flush();
      expect(first.store.values[('main', false)]!.lastPeerValidatedAt, isNull);

      var warmReads = 0;
      Future<RpcEndpointCandidateSample> warmRead({
        required RpcEndpointConfig endpoint,
        required String selectionId,
        required Duration timeout,
      }) async {
        warmReads++;
        return _sample(endpoint.normalizedLightwalletdUrl);
      }

      final second = _Harness(store: first.store, warmRead: warmRead);
      second.respond = (call) async =>
          call.urls.contains(_eu) ? [_sample(_eu)] : [];
      await second.notifier.ensureReady();
      await _flush();
      expect(warmReads, 0);
      expect(second.calls.first.urls, [_eu]);
      expect(
        second.container.read(rpcEndpointFailoverProvider).automaticProvisional,
        isTrue,
      );
      expect(second.store.values[('main', false)]!.lastPeerValidatedAt, isNull);

      second.now = second.now.add(const Duration(minutes: 1));
      second.respond = (call) async => [
        if (call.urls.contains(_kr)) _sample(_kr, 300),
        if (call.urls.contains(_us)) _sample(_us, 400),
      ];
      await second.notifier.ensureReady();
      await _flush();
      expect(
        second.container.read(rpcEndpointFailoverProvider).automaticProvisional,
        isFalse,
      );
      expect(
        second.store.values[('main', false)]!.lastPeerValidatedAt,
        second.now,
      );

      final third = _Harness(store: second.store, warmRead: warmRead)
        ..now = second.now;
      expect((await third.notifier.ensureReady()).lightwalletdUrl, _eu);
      expect(third.calls, isEmpty);
      expect(warmReads, 1);
    },
  );

  test(
    'a cache hint schedules one full comparison after sync starts',
    () async {
      final harness = _Harness();
      harness.store.values[('main', false)] = AutomaticRpcEndpointCache(
        presetId: 'eu-zec-stardust',
        observedAt: harness.now,
      );
      await harness.notifier.ensureReady();
      await _flush();
      expect(harness.fullCalls, isEmpty);
      harness.notifier.startInitialComparisonAfterSyncStart();
      await _flush();
      expect(harness.fullCalls, hasLength(1));
      expect(harness.fullCalls.single.urls, hasLength(13));
      harness.notifier.startInitialComparisonAfterSyncStart();
      await _flush();
      expect(harness.fullCalls, hasLength(1));
    },
  );

  for (final caseName in ['small improvement', 'current failed', 'failure']) {
    test('optional full comparison retains current on $caseName', () async {
      final harness = _Harness()
        ..respond = (_) async => [_sample(_eu, 1000), _sample(_kr, 1500)];
      harness.fullRespond = (_) async => switch (caseName) {
        'small improvement' => [_sample(_eu, 1000), _sample(_kr, 900)],
        'current failed' => [_sample(_kr, 100), _sample(_us, 300)],
        _ => throw StateError('optional timeout'),
      };
      await harness.notifier.ensureReady();
      harness.notifier.startInitialComparisonAfterSyncStart();
      await _flush();
      harness.notifier.applyPendingInitialComparison();
      expect(harness.notifier.currentEndpoint.lightwalletdUrl, _eu);
      expect(
        harness.container.read(rpcEndpointFailoverProvider).automaticReady,
        isTrue,
      );
      expect(
        harness.store.values[('main', false)]?.presetId,
        'eu-zec-stardust',
      );
    });
  }

  group('full-pool height correction', () {
    _Harness harness({
      NetworkPrivacyState route = const NetworkPrivacyState.off(),
      int height = 100,
    }) {
      final h = _Harness(route: route)
        ..respond = (_) async => [_sample(_eu, 20), _sample(_kr, 30)];
      h.fullRespond = (_) async => [
        _sample(_eu, 20, height),
        _sample(_kr, 1500, 110),
        _sample(_us, 2000, 110),
      ];
      return h;
    }

    Future<void> compare(_Harness h) async {
      await h.notifier.ensureReady();
      h.notifier.startInitialComparisonAfterSyncStart();
      await _flush();
    }

    for (final tor in [false, true]) {
      for (final height in [100, 10000]) {
        test(
          '${tor ? 'Tor' : 'direct'} height $height defers correction to a slower corroborated peer',
          () async {
            final h = harness(
              route: tor ? _torReady : const NetworkPrivacyState.off(),
              height: height,
            );
            await compare(h);
            expect(h.notifier.currentEndpoint.lightwalletdUrl, _eu);
            expect(h.notifier.hasPendingHeightCorrection, isTrue);
            expect(
              h.container
                  .read(rpcEndpointFailoverProvider)
                  .automaticProvisional,
              isTrue,
            );
            expect(h.store.values[('main', tor)]!.presetId, 'kr-zec-stardust');
            h.notifier.applyPendingInitialComparison();
            expect(h.notifier.currentEndpoint.lightwalletdUrl, _kr);
            expect(h.notifier.hasPendingHeightCorrection, isFalse);
            expect(
              h.container
                  .read(rpcEndpointFailoverProvider)
                  .automaticProvisional,
              isFalse,
            );
            expect(h.calls, hasLength(1));
            expect(h.fullCalls, hasLength(1));
          },
        );
      }
    }

    for (final samples in <List<RpcEndpointCandidateSample>>[
      [
        _sample(_eu, 20),
        _sample(_kr, 30),
        _sample(_us, 200, 110),
        _sample('https://eu.zec.rocks:443', 300, 110),
      ],
      [_sample(_eu, 20, 100), _sample(_kr, 30, 102), _sample(_us, 40, 104)],
      [_sample(_eu, 20), _sample(_kr, 30, 110)],
    ]) {
      test(
        'inconclusive clusters ${samples.map((s) => s.height).join(',')} retain current',
        () async {
          final h = harness()..fullRespond = (_) async => samples;
          await compare(h);
          expect(h.notifier.hasPendingHeightCorrection, isFalse);
          h.notifier.applyPendingInitialComparison();
          expect(h.notifier.currentEndpoint.lightwalletdUrl, _eu);
          expect(h.store.values[('main', false)]!.presetId, 'eu-zec-stardust');
        },
      );
    }

    test(
      'single current successes cannot replace the saved correction or renew its proof',
      () async {
        final h = harness();
        await compare(h);
        final proofAt = h.store.values[('main', false)]!.lastPeerValidatedAt;
        h.now = h.now.add(const Duration(minutes: 1));
        expect(await h.notifier.getLatestBlockHeight(), BigInt.from(100));
        await _flush();
        expect(h.notifier.currentEndpoint.lightwalletdUrl, _eu);
        expect(h.notifier.hasPendingHeightCorrection, isTrue);
        expect(h.store.values[('main', false)]!.presetId, 'kr-zec-stardust');
        expect(h.store.values[('main', false)]!.lastPeerValidatedAt, proofAt);
        expect(
          h.calls,
          hasLength(1),
          reason: 'optional validation must not consume a pending correction',
        );
      },
    );

    test(
      'catching up before applying cancels correction and restores the corroborated current cache',
      () async {
        final h = harness();
        await compare(h);
        final proofAt = h.store.values[('main', false)]!.lastPeerValidatedAt;
        h.now = h.now.add(const Duration(seconds: 6));
        h.readHeight = () async => BigInt.from(110);
        expect(await h.notifier.getLatestBlockHeight(), BigInt.from(110));
        await _flush();
        expect(h.notifier.hasPendingHeightCorrection, isFalse);
        h.notifier.applyPendingInitialComparison();
        expect(h.notifier.currentEndpoint.lightwalletdUrl, _eu);
        expect(
          h.container.read(rpcEndpointFailoverProvider).automaticProvisional,
          isFalse,
        );
        expect(h.store.values[('main', false)]!.presetId, 'eu-zec-stardust');
        expect(h.store.values[('main', false)]!.lastPeerValidatedAt, proofAt);
        expect(h.calls, hasLength(1));
      },
    );

    test(
      'a newer current response during the sweep overrides the old batch observation',
      () async {
        final h = harness();
        final full = Completer<List<RpcEndpointCandidateSample>>();
        h.fullRespond = (_) => full.future;
        await compare(h);
        final startedAt = h.now;
        h.now = h.now.add(const Duration(seconds: 6));
        h.readHeight = () async => BigInt.from(110);
        await h.notifier.getLatestBlockHeight();
        full.complete([
          for (final url in [_eu, _kr, _us])
            RpcEndpointCandidateSample(
              url: url,
              height: BigInt.from(url == _eu ? 100 : 110),
              latency: const Duration(seconds: 2),
              observedAt: startedAt,
            ),
        ]);
        await _flush();
        expect(h.notifier.hasPendingHeightCorrection, isFalse);
        h.notifier.applyPendingInitialComparison();
        expect(h.notifier.currentEndpoint.lightwalletdUrl, _eu);
      },
    );

    test(
      'restart reuses the corroborated replacement without probing the outlier',
      () async {
        final h = harness();
        await compare(h);
        var warmReads = 0;
        final restarted = _Harness(
          store: h.store,
          warmRead:
              ({
                required endpoint,
                required selectionId,
                required timeout,
              }) async {
                warmReads++;
                return _sample(endpoint.normalizedLightwalletdUrl, 50, 110);
              },
        );
        expect((await restarted.notifier.ensureReady()).lightwalletdUrl, _kr);
        expect(warmReads, 1);
        expect(restarted.calls, isEmpty);
      },
    );

    test(
      'a delayed sweep retains actual observation age and cannot refresh old correction proof',
      () async {
        final h = harness();
        final observedAt = h.now;
        h.fullRespond = (_) async {
          h.now = h.now.add(const Duration(minutes: 4));
          return [
            for (final url in [_eu, _kr, _us])
              RpcEndpointCandidateSample(
                url: url,
                height: BigInt.from(url == _eu ? 100 : 110),
                latency: const Duration(milliseconds: 100),
                observedAt: observedAt,
              ),
          ];
        };
        await compare(h);
        expect(h.notifier.hasPendingHeightCorrection, isTrue);
        h.notifier.applyPendingInitialComparison();
        await _flush();
        expect(h.notifier.currentEndpoint.lightwalletdUrl, _kr);
        expect(
          h.store.values[('main', false)]!.lastPeerValidatedAt,
          observedAt,
        );
        expect(
          h.store.values[('main', false)]!.lastNetworkVerifiedAt,
          observedAt,
        );
      },
    );

    test(
      'expired correction is discarded without trusting the outlier',
      () async {
        final h = harness();
        await compare(h);
        h.now = h.now.add(const Duration(minutes: 5));
        expect(h.notifier.hasPendingHeightCorrection, isFalse);
        h.notifier.applyPendingInitialComparison();
        await _flush();
        expect(h.notifier.currentEndpoint.lightwalletdUrl, _eu);
        expect(h.store.values[('main', false)]!.lastPeerValidatedAt, isNull);
      },
    );

    for (final offset in [
      const Duration(minutes: -6),
      const Duration(seconds: 1),
    ]) {
      test(
        'invalid observation time $offset cannot establish a correction',
        () async {
          final h = harness();
          h.fullRespond = (_) async => [
            for (final url in [_eu, _kr, _us])
              RpcEndpointCandidateSample(
                url: url,
                height: BigInt.from(url == _eu ? 100 : 110),
                latency: const Duration(milliseconds: 100),
                observedAt: h.now.add(offset),
              ),
          ];
          await compare(h);
          expect(h.notifier.hasPendingHeightCorrection, isFalse);
        },
      );
    }

    for (final action in ['lock', 'background', 'manual', 'Tor', 'reset']) {
      test('a pending correction is revoked by $action', () async {
        final h = harness();
        await compare(h);
        expect(h.notifier.hasPendingHeightCorrection, isTrue);
        switch (action) {
          case 'lock':
            h.security.publish(
              const AppSecurityState(
                isPasswordConfigured: true,
                isUnlocked: false,
              ),
            );
          case 'background':
            h.notifier.cancelAutomaticSelection();
          case 'manual':
            h.endpoint.publish(_custom);
          case 'Tor':
            h.privacy.publish(_torReady);
          case 'reset':
            await h.notifier.clearAutomaticSelectionCache();
        }
        expect(h.notifier.hasPendingHeightCorrection, isFalse);
        h.notifier.applyPendingInitialComparison();
        expect(
          h.notifier.currentEndpoint.lightwalletdUrl,
          action == 'manual' ? _custom.lightwalletdUrl : _eu,
        );
      });
    }
  });

  for (final action in ['lock', 'background', 'manual', 'Tor', 'reset']) {
    test('late complete comparison is discarded after $action', () async {
      final full = Completer<List<RpcEndpointCandidateSample>>();
      final harness = _Harness()
        ..respond = (_) async => [_sample(_eu, 1000), _sample(_kr, 1500)];
      harness.fullRespond = (_) => full.future;
      await harness.notifier.ensureReady();
      harness.notifier.startInitialComparisonAfterSyncStart();
      await _flush();
      expect(harness.fullCalls, hasLength(1));
      switch (action) {
        case 'lock':
          harness.security.publish(
            const AppSecurityState(
              isPasswordConfigured: true,
              isUnlocked: false,
            ),
          );
        case 'background':
          harness.notifier.cancelAutomaticSelection();
        case 'manual':
          harness.endpoint.publish(_custom);
        case 'Tor':
          harness.privacy.publish(_torReady);
        case 'reset':
          await harness.notifier.clearAutomaticSelectionCache();
      }
      await _flush();
      final writes = harness.store.writes.length;
      full.complete([_sample(_eu, 1000), _sample(_kr, 100)]);
      await _flush();
      expect(harness.cancelled, hasLength(1));
      expect(harness.store.writes, hasLength(writes));
      expect(
        harness.notifier.currentEndpoint.lightwalletdUrl,
        action == 'manual' ? _custom.lightwalletdUrl : _eu,
      );
    });
  }

  test('failure recovery supersedes complete comparison', () async {
    final full = Completer<List<RpcEndpointCandidateSample>>();
    final harness = _Harness()
      ..respond = (call) async => [
        if (call.urls.contains(_eu)) _sample(_eu, 1000),
        _sample(_kr, 1500),
        _sample(_us, 1700),
      ];
    harness.fullRespond = (_) => full.future;
    final selected = await harness.notifier.ensureReady();
    harness.notifier.startInitialComparisonAfterSyncStart();
    await _flush();
    expect(
      await harness.notifier.switchToFallbackFor(
        StateError('network: connection reset'),
        endpoint: selected,
        operation: 'sync',
      ),
      isTrue,
    );
    expect(harness.cancelled, hasLength(1));
    full.complete([_sample(_eu, 1), _sample(_kr, 1000)]);
    await _flush();
    expect(harness.notifier.currentEndpoint.lightwalletdUrl, _kr);
  });

  test('an expired recommendation cannot replace the current server', () async {
    final harness = _Harness()
      ..respond = (_) async => [_sample(_eu, 1000), _sample(_kr, 1500)];
    harness.fullRespond = (_) async => [_sample(_eu, 1000), _sample(_kr, 100)];
    await harness.notifier.ensureReady();
    harness.notifier.startInitialComparisonAfterSyncStart();
    await _flush();
    harness.now = harness.now.add(const Duration(minutes: 6));
    harness.notifier.applyPendingInitialComparison();
    await _flush();
    expect(harness.notifier.currentEndpoint.lightwalletdUrl, _eu);
    expect(harness.store.values[('main', false)]?.presetId, 'eu-zec-stardust');
  });
  group('creation birthday confirmation', () {
    _Harness birthdayHarness({
      RpcEndpointConfig? endpoint,
      NetworkPrivacyState route = const NetworkPrivacyState.off(),
      RpcEndpointWarmTipReader? warmRead,
      AutomaticRpcEndpointSettings settings =
          const AutomaticRpcEndpointSettings(),
    }) => _Harness(
      endpoint: endpoint,
      route: route,
      warmRead: warmRead,
      settings: settings,
    )..respond = (call) async => [if (call.urls.contains(_eu)) _sample(_eu)];
    const rocks = 'https://eu.zec.rocks:443';

    test(
      'reuses a fresh two-operator pair and chooses the lower height',
      () async {
        final h = birthdayHarness();
        h.respond = (_) async => [
          _sample(_eu, 100, 102),
          _sample(rocks, 300, 100),
        ];
        expect(await h.notifier.getCreationBirthdayHeight(), BigInt.from(100));
        expect(h.calls, hasLength(1));
        expect(h.birthdayCalls, isEmpty);
        expect(h.notifier.currentEndpoint.lightwalletdUrl, _eu);
      },
    );

    test(
      'reuses a fresh same-operator pair without additional probes',
      () async {
        final h = birthdayHarness();
        h.respond = (_) async => [
          _sample(_eu, 100, 102),
          _sample(_kr, 300, 100),
        ];
        expect(await h.notifier.getCreationBirthdayHeight(), BigInt.from(100));
        expect(h.birthdayCalls, isEmpty);
        expect(h.calls, hasLength(1));
      },
    );

    test(
      'prefers an already available agreeing observation from another operator',
      () async {
        final h = birthdayHarness();
        h.respond = (call) async => [
          if (call.urls.contains(_eu)) _sample(_eu, 100, 100),
          if (call.urls.contains(_kr)) _sample(_kr, 200, 99),
          if (call.urls.contains(rocks)) _sample(rocks, 300, 101),
        ];
        expect(await h.notifier.getCreationBirthdayHeight(), BigInt.from(100));
        expect(h.birthdayCalls, isEmpty);
      },
    );

    test(
      'duplicate responses from the selected URL cannot confirm its height',
      () async {
        final h = birthdayHarness();
        h.respond = (call) async => [
          if (call.urls.contains(_eu)) ...[_sample(_eu), _sample(_eu)],
        ];
        h.birthdayRespond = (_) async => [];
        expect(await h.notifier.getCreationBirthdayHeight(), BigInt.from(100));
        expect(h.birthdayCalls, hasLength(1));
        expect(
          h.birthdayCalls.every((call) => !call.urls.contains(_eu)),
          isTrue,
        );
      },
    );

    for (final tor in [false, true]) {
      test(
        '${tor ? 'Tor' : 'direct'} peer race accepts a regional peer when the other operator is unavailable',
        () async {
          final h = birthdayHarness(
            route: tor ? _torReady : const NetworkPrivacyState.off(),
          );
          h.birthdayRespond = (call) async => [
            if (call.urls.contains(_us)) _sample(_us, 80, 99),
          ];
          expect(await h.notifier.getCreationBirthdayHeight(), BigInt.from(99));
          expect(h.birthdayCalls, hasLength(1));
          expect(h.birthdayCalls.single.urls, [rocks, _us]);
          expect(
            h.birthdayCalls.single.maxConcurrency,
            tor ? 2 : h.birthdayCalls.single.urls.length,
          );
          expect(
            h.birthdayCalls.single.totalTimeout,
            lessThanOrEqualTo(
              tor ? const Duration(seconds: 15) : const Duration(seconds: 6),
            ),
          );
          expect(h.fullCalls, isEmpty);
          expect(h.notifier.currentEndpoint.lightwalletdUrl, _eu);
        },
      );
    }

    test(
      'peer disagreement uses the selected height without more probes',
      () async {
        final h = birthdayHarness();
        h.respond = (call) async => [
          if (call.urls.contains(_eu)) _sample(_eu, 100, 100),
          if (call.urls.contains(_kr)) _sample(_kr, 300, 97),
        ];
        expect(await h.notifier.getCreationBirthdayHeight(), BigInt.from(100));
        expect(h.birthdayCalls, isEmpty);
        expect(h.notifier.currentEndpoint.lightwalletdUrl, _eu);
      },
    );

    test(
      'an uncorroborated valid u32 selected height remains usable',
      () async {
        final h = birthdayHarness();
        h.respond = (call) async => [
          if (call.urls.contains(_eu)) _sample(_eu, 20, 4000000000),
        ];
        h.birthdayRespond = (call) async => [
          for (final url in call.urls) _sample(url, 100, 3500000),
        ];
        expect(
          await h.notifier.getCreationBirthdayHeight(),
          BigInt.from(4000000000),
        );
        expect(h.birthdayCalls, hasLength(1));
        expect(
          h.container.read(rpcEndpointFailoverProvider).automaticProvisional,
          isTrue,
        );
        expect(h.store.values[('main', false)]?.lastPeerValidatedAt, isNull);
        expect(h.notifier.currentEndpoint.lightwalletdUrl, _eu);
        expect(
          h.container.read(rpcEndpointFailoverProvider).automaticReady,
          isTrue,
        );
      },
    );

    for (final value in [0, -1, 0x100000000]) {
      test('rejects out-of-range birthday $value', () async {
        final h = birthdayHarness();
        h.respond = (call) async => [
          if (call.urls.contains(_eu)) _sample(_eu, 20, value),
        ];
        h.birthdayRespond = (call) async => [
          for (final url in call.urls) _sample(url, 100, value),
        ];
        await expectLater(
          h.notifier.getCreationBirthdayHeight(),
          throwsStateError,
        );
      });
    }

    test(
      'cached route and peer timestamps are not current-height proof',
      () async {
        final h = birthdayHarness(
          warmRead:
              ({
                required endpoint,
                required selectionId,
                required timeout,
              }) async => _sample(_eu),
        );
        h.store.values[('main', false)] = AutomaticRpcEndpointCache(
          presetId: 'eu-zec-stardust',
          endpointUrl: _eu,
          observedAt: h.now,
          lastSuccessAt: h.now,
          lastPeerValidatedAt: h.now,
          lastNetworkVerifiedAt: h.now,
          lastBenchmarkAt: h.now,
        );
        h.birthdayRespond = (call) async => [
          for (final url in call.urls) _sample(url),
        ];
        expect(await h.notifier.getCreationBirthdayHeight(), BigInt.from(100));
        expect(h.calls, isEmpty);
        expect(h.birthdayCalls.single.urls, [rocks, _us]);
      },
    );

    for (final future in [false, true]) {
      test('ignores ${future ? 'future' : 'old'} receipt times', () async {
        final h = birthdayHarness();
        h.respond = (call) async => [
          for (final url in [_eu, rocks].where(call.urls.contains))
            RpcEndpointCandidateSample(
              url: url,
              height: BigInt.from(900),
              latency: const Duration(milliseconds: 100),
              observedAt: h.now.add(Duration(seconds: future ? 10 : -10)),
            ),
        ];
        h.birthdayRespond = (call) async => [
          for (final url in call.urls) _sample(url, 100, 100),
        ];
        expect(await h.notifier.getCreationBirthdayHeight(), BigInt.from(100));
        expect(h.birthdayCalls.map((call) => call.urls), [
          [_eu],
          [rocks, _us],
        ]);
      });
    }

    test(
      'retains this call selected height when a slow Tor peer outlives its freshness',
      () async {
        final h = birthdayHarness(route: _torReady);
        h.respond = (_) async => [_sample(_eu, 100, 102)];
        h.birthdayRespond = (call) async {
          if (h.birthdayCalls.length == 1) {
            h.now = h.now.add(const Duration(seconds: 8));
          }
          return [
            for (final url in call.urls)
              RpcEndpointCandidateSample(
                url: url,
                height: BigInt.from(100),
                latency: const Duration(seconds: 8),
                observedAt: h.now,
              ),
          ];
        };
        expect(await h.notifier.getCreationBirthdayHeight(), BigInt.from(102));
        expect(h.birthdayCalls, hasLength(1));
        expect(h.birthdayCalls.single.urls, [rocks, _us]);
        expect(h.birthdayCalls.every((c) => c.maxConcurrency == 2), isTrue);
      },
    );

    for (final failure in [
      'peer timeout',
      'too many active selections',
      'local worker failed',
      'no healthy automatic endpoint',
    ]) {
      test(
        'optional $failure uses selected height without cooldown or retry',
        () async {
          final h = birthdayHarness();
          h.birthdayRespond = (_) async => throw StateError(failure);
          expect(
            await h.notifier.getCreationBirthdayHeight(),
            BigInt.from(100),
          );
          expect(h.birthdayCalls, hasLength(1));
          expect(h.notifier.currentEndpoint.lightwalletdUrl, _eu);
          expect(h.store.values[('main', false)]?.lastPeerValidatedAt, isNull);
          expect((await h.notifier.ensureReady()).lightwalletdUrl, _eu);
        },
      );
    }

    for (final error in [
      'Network privacy blocked: Tor is unavailable',
      'Automatic endpoint selection: cancelled',
    ]) {
      test(
        'native control signal $error still aborts with unchanged Dart route',
        () async {
          final h = birthdayHarness();
          h.birthdayRespond = (_) async => throw StateError(error);
          await expectLater(
            h.notifier.getCreationBirthdayHeight(),
            throwsStateError,
          );
          expect(h.birthdayCalls, hasLength(1));
        },
      );
    }

    test(
      'a missing selected height cannot fall back to a peer or a default',
      () async {
        final h = birthdayHarness();
        h.respond = (_) async => [
          RpcEndpointCandidateSample(
            url: _eu,
            height: BigInt.from(100),
            latency: const Duration(milliseconds: 100),
            observedAt: h.now.subtract(const Duration(seconds: 10)),
          ),
        ];
        h.birthdayRespond = (_) async => [];
        await expectLater(
          h.notifier.getCreationBirthdayHeight(),
          throwsStateError,
        );
        expect(h.birthdayCalls.single.urls, [_eu]);
      },
    );

    test('selected height retrieval failure remains a hard error', () async {
      final h = birthdayHarness();
      h.respond = (_) async => [
        RpcEndpointCandidateSample(
          url: _eu,
          height: BigInt.from(100),
          latency: const Duration(milliseconds: 100),
          observedAt: h.now.subtract(const Duration(seconds: 10)),
        ),
      ];
      h.birthdayRespond = (_) async =>
          throw TimeoutException('selected request timed out');
      await expectLater(
        h.notifier.getCreationBirthdayHeight(),
        throwsA(isA<TimeoutException>()),
      );
      expect(h.birthdayCalls.single.urls, [_eu]);
    });

    test(
      'a fresh lower agreeing peer is preferred to the selected snapshot',
      () async {
        final h = birthdayHarness();
        h.respond = (_) async => [_sample(_eu, 100, 102)];
        h.birthdayRespond = (_) async => [_sample(rocks, 100, 100)];
        expect(await h.notifier.getCreationBirthdayHeight(), BigInt.from(100));
        expect(h.birthdayCalls, hasLength(1));
      },
    );

    for (final age in [-10, 10]) {
      test(
        'invalid peer receipt age $age cannot replace selected height',
        () async {
          final h = birthdayHarness();
          h.respond = (_) async => [_sample(_eu, 100, 102)];
          h.birthdayRespond = (_) async => [
            RpcEndpointCandidateSample(
              url: rocks,
              height: BigInt.from(100),
              latency: const Duration(milliseconds: 100),
              observedAt: h.now.add(Duration(seconds: age)),
            ),
          ];
          expect(
            await h.notifier.getCreationBirthdayHeight(),
            BigInt.from(102),
          );
          expect(h.birthdayCalls, hasLength(1));
        },
      );
    }

    test(
      'a later birthday call refreshes an expired selected snapshot',
      () async {
        final h = birthdayHarness();
        h.birthdayRespond = (_) async => [];
        expect(await h.notifier.getCreationBirthdayHeight(), BigInt.from(100));
        h.now = h.now.add(const Duration(seconds: 8));
        h.birthdayCalls.clear();
        h.birthdayRespond = (call) async => [
          for (final url in call.urls) _sample(url, 100, 200),
        ];
        expect(await h.notifier.getCreationBirthdayHeight(), BigInt.from(200));
        expect(h.birthdayCalls.map((call) => call.urls), [
          [_eu],
          [rocks, _us],
        ]);
      },
    );

    for (final tor in [false, true]) {
      test(
        '${tor ? 'Tor' : 'direct'} peer timeout returns selected height within one budget',
        () async {
          final h = birthdayHarness(
            route: tor ? _torReady : const NetworkPrivacyState.off(),
            settings: const AutomaticRpcEndpointSettings(
              directBudget: Duration(milliseconds: 100),
              torBudget: Duration(milliseconds: 120),
            ),
          );
          final peer = Completer<List<RpcEndpointCandidateSample>>();
          h.birthdayRespond = (_) => peer.future;
          final watch = Stopwatch()..start();
          expect(
            await h.notifier.getCreationBirthdayHeight(),
            BigInt.from(100),
          );
          expect(h.birthdayCalls, hasLength(1));
          expect(watch.elapsed, lessThan(const Duration(seconds: 2)));
          expect(h.cancelled, isNotEmpty);
          peer.complete([_sample(rocks, 100, 99)]);
          await _flush();
          expect(h.store.values[('main', tor)]?.lastPeerValidatedAt, isNull);
          expect(h.notifier.currentEndpoint.lightwalletdUrl, _eu);
        },
      );
    }

    test(
      'concurrent birthday callers share a confirmation but ordinary work stays fast',
      () async {
        final peer = Completer<List<RpcEndpointCandidateSample>>();
        final h = birthdayHarness();
        h.birthdayRespond = (_) => peer.future;
        final first = h.notifier.getCreationBirthdayHeight();
        final second = h.notifier.getCreationBirthdayHeight();
        await _flush();
        expect(h.birthdayCalls, hasLength(1));
        expect((await h.notifier.ensureReady()).lightwalletdUrl, _eu);
        peer.complete([_sample(rocks)]);
        expect(await first, BigInt.from(100));
        expect(await second, BigInt.from(100));
      },
    );

    for (final action in [
      'lock',
      'background',
      'route',
      'manual',
      'reset',
      'dispose',
    ]) {
      test(
        'cancels birthday confirmation on $action and ignores a late peer',
        () async {
          final peer = Completer<List<RpcEndpointCandidateSample>>();
          final h = birthdayHarness();
          h.birthdayRespond = (_) => peer.future;
          final result = h.notifier.getCreationBirthdayHeight();
          final rejection = expectLater(result, throwsStateError);
          await _flush();
          switch (action) {
            case 'lock':
              h.security.publish(
                const AppSecurityState(
                  isPasswordConfigured: true,
                  isUnlocked: false,
                ),
              );
            case 'background':
              h.notifier.cancelAutomaticSelection();
            case 'route':
              h.privacy.publish(_torReady);
            case 'manual':
              h.endpoint.publish(_custom);
            case 'reset':
              await h.notifier.clearAutomaticSelectionCache();
            case 'dispose':
              h.container.dispose();
          }
          await rejection;
          peer.complete([_sample(rocks)]);
          await _flush();
          expect(h.cancelled, isNotEmpty);
        },
      );
    }

    test(
      'manual and custom selections retain their single-server policy',
      () async {
        for (final endpoint in [
          _custom,
          const RpcEndpointConfig(
            networkName: 'main',
            lightwalletdUrl: _eu,
            presetId: 'eu-zec-stardust',
          ),
        ]) {
          final h = birthdayHarness(endpoint: endpoint);
          h.readHeight = () async => BigInt.from(123);
          expect(
            await h.notifier.getCreationBirthdayHeight(),
            BigInt.from(123),
          );
          expect(h.calls, isEmpty);
          expect(h.birthdayCalls, isEmpty);
        }
      },
    );
  });
}

class _Call {
  const _Call(
    this.urls,
    this.probeTimeout,
    this.totalTimeout,
    this.maxConcurrency,
  );
  final List<String> urls;
  final Duration probeTimeout;
  final Duration totalTimeout;
  final int maxConcurrency;
}

class _Harness {
  _Harness({
    RpcEndpointConfig? endpoint,
    NetworkPrivacyState route = const NetworkPrivacyState.off(),
    _Store? store,
    RpcEndpointWarmTipReader? warmRead,
    AutomaticRpcEndpointSettings settings =
        const AutomaticRpcEndpointSettings(),
  }) : endpoint = _Endpoint(endpoint ?? defaultRpcEndpointConfig('main')),
       privacy = _Privacy(route),
       store = store ?? _Store() {
    container = ProviderContainer(
      overrides: [
        rpcEndpointProvider.overrideWith(() => this.endpoint),
        networkPrivacyProvider.overrideWith(() => privacy),
        appSecurityProvider.overrideWith(() => security),
        automaticRpcEndpointStoreProvider.overrideWithValue(this.store),
        automaticRpcEndpointSettingsProvider.overrideWithValue(settings),
        if (warmRead != null)
          rpcEndpointWarmTipReaderProvider.overrideWithValue(warmRead),
        rpcEndpointFailoverClockProvider.overrideWithValue(() => now),
        rpcEndpointSelectionCancelProvider.overrideWithValue(cancelled.add),
        rpcEndpointFailoverChainNameGetterProvider.overrideWithValue(
          (_) async => throw StateError('Unexpected manual-primary probe'),
        ),
        rpcEndpointFailoverLatestBlockHeightGetterProvider.overrideWithValue((
          url,
          network,
        ) {
          heightReads.add((url, network));
          return readHeight();
        }),
        rpcEndpointCandidatesProbeProvider.overrideWithValue(({
          required urls,
          required network,
          required selectionId,
          required probeTimeout,
          required totalTimeout,
          required maxConcurrency,
        }) {
          expect(network, 'main');
          final call = _Call(urls, probeTimeout, totalTimeout, maxConcurrency);
          // Birthday confirmation uses the same early-return probe as selection.
          final birthday = selectionId.contains('-birthday-');
          (birthday ? birthdayCalls : calls).add(call);
          return (birthday ? birthdayRespond : respond)(call).then((samples) {
            expect(
              samples.every((sample) => urls.contains(sample.url)),
              isTrue,
              reason: 'A probe fixture must only return requested hosts',
            );
            return samples;
          });
        }),
        rpcEndpointFullCandidatesProbeProvider.overrideWithValue(({
          required urls,
          required network,
          required selectionId,
          required probeTimeout,
          required totalTimeout,
          required maxConcurrency,
        }) {
          expect(network, 'main');
          final call = _Call(urls, probeTimeout, totalTimeout, maxConcurrency);
          fullCalls.add(call);
          return fullRespond(call);
        }),
      ],
    );
    addTearDown(container.dispose);
  }
  late final ProviderContainer container;
  final _Endpoint endpoint;
  final _Privacy privacy;
  final _Security security = _Security();
  final _Store store;
  final List<_Call> calls = [];
  final List<_Call> fullCalls = [];
  final List<_Call> birthdayCalls = [];
  Future<List<RpcEndpointCandidateSample>> Function(_Call) birthdayRespond =
      (call) async => [for (final url in call.urls) _sample(url)];
  Future<List<RpcEndpointCandidateSample>> Function(_Call) fullRespond =
      (_) async => [_sample(_eu), _sample(_kr, 300)];
  final List<String> cancelled = [];
  final List<(String, String)> heightReads = [];
  DateTime now = DateTime.utc(2026, 11, 5);
  Future<BigInt> Function() readHeight = () async => BigInt.from(100);
  Future<List<RpcEndpointCandidateSample>> Function(_Call) respond =
      (call) async => [
        if (call.urls.contains(_eu)) _sample(_eu),
        if (call.urls.contains(_kr)) _sample(_kr, 300),
      ];
  RpcEndpointFailoverNotifier get notifier =>
      container.read(rpcEndpointFailoverProvider.notifier);
}

class _Endpoint extends RpcEndpointNotifier {
  _Endpoint(this.initial);
  final RpcEndpointConfig initial;
  @override
  RpcEndpointConfig build() => initial;
  void publish(RpcEndpointConfig next) => state = next;
}

class _Privacy extends NetworkPrivacyNotifier {
  _Privacy(this.initial);
  final NetworkPrivacyState initial;
  @override
  NetworkPrivacyState build() => initial;
  void publish(NetworkPrivacyState next) => state = next;
}

class _Security extends AppSecurityNotifier {
  @override
  AppSecurityState build() =>
      const AppSecurityState(isPasswordConfigured: false, isUnlocked: false);
  void publish(AppSecurityState next) => state = next;
}

class _Store implements AutomaticRpcEndpointStore {
  final Map<(String, bool), AutomaticRpcEndpointCache> values = {};
  final List<(String, bool)> reads = [];
  final List<(String, bool)> writes = [];
  int clears = 0;
  bool fail = false;
  Future<void>? beforeWrite;
  @override
  Future<AutomaticRpcEndpointCache?> read(String network, bool tor) async {
    if (fail) throw StateError('Storage unavailable');
    reads.add((network, tor));
    return values[(network, tor)];
  }

  @override
  Future<void> write(
    String network,
    bool tor,
    AutomaticRpcEndpointCache cache,
  ) async {
    if (fail) throw StateError('Storage unavailable');
    await beforeWrite;
    writes.add((network, tor));
    values[(network, tor)] = cache;
  }

  @override
  Future<void> clear() async {
    clears++;
    values.clear();
  }
}
