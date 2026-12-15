import 'dart:async';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zcash_wallet/src/core/config/bonsai_regtest.dart';
import 'package:zcash_wallet/src/core/config/rpc_endpoint_config.dart';
import 'package:zcash_wallet/src/features/home/widgets/home_balance_breakdown.dart';
import 'package:zcash_wallet/src/features/quantum_safe/quantum_safe_hardware.dart';
import 'package:zcash_wallet/src/features/send/services/quantum_safe_operation_lifecycle.dart';
import 'package:zcash_wallet/src/providers/account_provider.dart';
import 'package:zcash_wallet/src/providers/post_quantum_activation_provider.dart';
import 'package:zcash_wallet/src/providers/receive_address_provider.dart';
import 'package:zcash_wallet/src/providers/rpc_endpoint_provider.dart';

/// Deterministic property-style and widget boundary tests for the Flutter/Dart
/// Bonsai layer: `QuantumSafeOperationLifecycle` concurrency invariants,
/// NU8 activation gating, and hardware-account omission in
/// `quantumSafeReceiveAvailableProvider` and `homeShowsQuantumSafe`.
void main() {
  group('QuantumSafeOperationLifecycle randomized concurrency invariants', () {
    test('50 randomized concurrent operation / quiesce / resume sequences never deadlock or leak leases', () async {
      final rng = Random(0xB045A1);

      for (var trial = 0; trial < 50; trial++) {
        final lifecycle = QuantumSafeOperationLifecycle();
        final inFlight = <Completer<int>>[];
        final futures = <Future<void>>[];
        var pauseDepth = 0;

        for (var step = 0; step < 25; step++) {
          final action = rng.nextInt(5);
          if (action == 0 || action == 1) {
            // Start an operation (may succeed or throw)
            final completer = Completer<int>();
            final shouldFail = rng.nextBool();
            if (pauseDepth > 0) {
              await expectLater(
                lifecycle.run(() => completer.future),
                throwsStateError,
                reason: 'paused lifecycle (depth=$pauseDepth) must reject new operations',
              );
            } else {
              inFlight.add(completer);
              final f = lifecycle
                  .run(() async {
                    final v = await completer.future;
                    if (shouldFail) throw StateError('injected error $v');
                    return v;
                  })
                  .then((_) {}, onError: (_) {});
              futures.add(f);
            }
          } else if (action == 2 && inFlight.isNotEmpty) {
            // Complete a random in-flight operation
            final idx = rng.nextInt(inFlight.length);
            final c = inFlight.removeAt(idx);
            c.complete(step);
            await Future<void>.delayed(Duration.zero);
          } else if (action == 3) {
            // Quiesce & drain: must block until all accepted operations complete
            pauseDepth++;
            var drained = false;
            final drainFuture = lifecycle.quiesceAndDrain().then((_) {
              drained = true;
            });
            await Future<void>.delayed(Duration.zero);
            if (inFlight.isNotEmpty) {
              expect(
                drained,
                isFalse,
                reason: 'quiesceAndDrain must wait while ${inFlight.length} ops remain active',
              );
            }
            // Complete remaining ops while paused
            while (inFlight.isNotEmpty) {
              inFlight.removeLast().complete(step);
            }
            await drainFuture;
            expect(drained, isTrue);
          } else if (action == 4 && pauseDepth > 0) {
            lifecycle.resume();
            pauseDepth--;
          }
        }

        // Cleanup: release remaining ops and pauses; lifecycle must accept work again
        while (inFlight.isNotEmpty) {
          inFlight.removeLast().complete(0);
        }
        await Future.wait(futures);
        while (pauseDepth > 0) {
          lifecycle.resume();
          pauseDepth--;
        }
        expect(await lifecycle.run(() async => 42), 42);
      }
    });

    test('extra resume() calls never underflow pause depth below zero', () async {
      final lifecycle = QuantumSafeOperationLifecycle();
      lifecycle.resume();
      lifecycle.resume();
      final drain = lifecycle.quiesceAndDrain();
      await drain;
      // Still paused after 1 quiesce even after prior extra resumes
      await expectLater(lifecycle.run(() async => 1), throwsStateError);
      lifecycle.resume();
      expect(await lifecycle.run(() async => 1), 1);
    });
  });

  group('Post-quantum capability & NU8 activation gating', () {
    test('bonsaiConfiguredProvider reflects compiled-in SDK capability', () {
      final container = ProviderContainer();
      addTearDown(container.dispose);
      expect(bonsaiConfigured, isTrue);
      expect(container.read(bonsaiConfiguredProvider), isTrue);
    });

    testWidgets(
      'receive and home PQ surfaces stay hidden when postQuantumActiveProvider is false',
      (tester) async {
        final swAccount = AccountInfo(
          uuid: '00000000-0000-0000-0000-000000000001',
          name: 'software',
          order: 0,
          isHardware: false,
        );
        late bool receiveAvailable;
        late bool homeVisible;
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              postQuantumActiveProvider.overrideWithValue(false),
              bonsaiHardwareEnabledProvider.overrideWithValue(false),
              rpcEndpointProvider.overrideWith(_StaticRpcEndpointNotifier.new),
              accountProvider.overrideWith(
                () => _StaticAccountNotifier(
                  AccountState(
                    accounts: [swAccount],
                    activeAccountUuid: swAccount.uuid,
                  ),
                ),
              ),
            ],
            child: MaterialApp(
              home: Consumer(
                builder: (context, ref, _) {
                  receiveAvailable = ref.watch(
                    quantumSafeReceiveAvailableProvider,
                  );
                  homeVisible = homeShowsQuantumSafe(ref);
                  return const SizedBox.shrink();
                },
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(receiveAvailable, isFalse);
        expect(homeVisible, isFalse);
      },
    );
  });

  group('Hardware account omission gate in UI (device-1..8)', () {
    testWidgets(
      'positive control: receive and home PQ surfaces enable for software account when NU8 is active',
      (tester) async {
        final swAccount = AccountInfo(
          uuid: '00000000-0000-0000-0000-000000000001',
          name: 'software',
          order: 0,
          isHardware: false,
        );
        late bool receiveAvailable;
        late bool homeVisible;
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              postQuantumActiveProvider.overrideWithValue(true),
              bonsaiHardwareEnabledProvider.overrideWithValue(false),
              rpcEndpointProvider.overrideWith(_StaticRpcEndpointNotifier.new),
              accountProvider.overrideWith(
                () => _StaticAccountNotifier(
                  AccountState(
                    accounts: [swAccount],
                    activeAccountUuid: swAccount.uuid,
                  ),
                ),
              ),
            ],
            child: MaterialApp(
              home: Consumer(
                builder: (context, ref, _) {
                  receiveAvailable = ref.watch(
                    quantumSafeReceiveAvailableProvider,
                  );
                  homeVisible = homeShowsQuantumSafe(ref);
                  return const SizedBox.shrink();
                },
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(receiveAvailable, isTrue);
        expect(homeVisible, isTrue);
      },
    );

    for (final kind in HardwareSignerKind.values) {
      testWidgets(
        'receive and home PQ surfaces stay hidden for ${kind.name} hardware account even when NU8 is active',
        (tester) async {
          final hwAccount = AccountInfo(
            uuid: '00000000-0000-0000-0000-000000000002',
            name: kind.name,
            order: 0,
            isHardware: true,
            hardwareSignerKind: kind,
          );
          late bool receiveAvailable;
          late bool homeVisible;
          await tester.pumpWidget(
            ProviderScope(
              overrides: [
                postQuantumActiveProvider.overrideWithValue(true),
                bonsaiHardwareEnabledProvider.overrideWithValue(false),
                rpcEndpointProvider.overrideWith(
                  _StaticRpcEndpointNotifier.new,
                ),
                accountProvider.overrideWith(
                  () => _StaticAccountNotifier(
                    AccountState(
                      accounts: [hwAccount],
                      activeAccountUuid: hwAccount.uuid,
                    ),
                  ),
                ),
              ],
              child: MaterialApp(
                home: Consumer(
                  builder: (context, ref, _) {
                    receiveAvailable = ref.watch(
                      quantumSafeReceiveAvailableProvider,
                    );
                    homeVisible = homeShowsQuantumSafe(ref);
                    return const SizedBox.shrink();
                  },
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();
          expect(receiveAvailable, isFalse);
          expect(homeVisible, isFalse);
        },
      );
    }
  });
}

class _StaticAccountNotifier extends AccountNotifier {
  _StaticAccountNotifier(this._state);
  final AccountState _state;

  @override
  Future<AccountState> build() async => _state;
}

class _StaticRpcEndpointNotifier extends RpcEndpointNotifier {
  @override
  RpcEndpointConfig build() => defaultRpcEndpointConfig('main');
}
