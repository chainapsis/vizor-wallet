import 'dart:async';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zcash_wallet/l10n/app_localizations.dart';
import 'package:zcash_wallet/src/core/config/bonsai_regtest.dart';
import 'package:zcash_wallet/src/features/receive/widgets/bonsai_receive_button.dart';
import 'package:zcash_wallet/src/features/send/services/quantum_safe_operation_lifecycle.dart';
import 'package:zcash_wallet/src/providers/account_provider.dart';

/// Deterministic property-style and widget boundary tests for the Flutter/Dart
/// Bonsai layer: `QuantumSafeOperationLifecycle` concurrency invariants,
/// default Regtest build-define gating, and hardware-account omission in
/// `BonsaiReceiveButton`.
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

  group('Bonsai Regtest build-define & config gating', () {
    test('default test build does not claim bonsaiRegtestConfigured without defines', () {
      expect(bonsaiRegtestConfigured, isFalse);
      expect(kBonsaiNu71Height, -1);
      expect(kBonsaiActivationHeight, -1);
    });

    test('bonsaiRegtestConfiguredProvider defaults to false in non-regtest builds', () {
      final container = ProviderContainer();
      addTearDown(container.dispose);
      expect(container.read(bonsaiRegtestConfiguredProvider), isFalse);
    });

    testWidgets('BonsaiReceiveButton hides itself when bonsaiRegtestConfigured is false', (tester) async {
      final swAccount = AccountInfo(
        uuid: '00000000-0000-0000-0000-000000000001',
        name: 'software',
        order: 0,
        isHardware: false,
      );
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            bonsaiRegtestConfiguredProvider.overrideWithValue(false),
            accountProvider.overrideWith(
              () => _StaticAccountNotifier(
                AccountState(
                  accounts: [swAccount],
                  activeAccountUuid: swAccount.uuid,
                ),
              ),
            ),
          ],
          child: const MaterialApp(
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: Scaffold(body: BonsaiReceiveButton()),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('receive_quantum_safe_button')), findsNothing);
    });
  });

  group('Hardware account omission gate in UI (device-1..8)', () {
    testWidgets('positive control: BonsaiReceiveButton renders for software account when Bonsai is enabled', (tester) async {
      final swAccount = AccountInfo(
        uuid: '00000000-0000-0000-0000-000000000001',
        name: 'software',
        order: 0,
        isHardware: false,
      );
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            bonsaiRegtestConfiguredProvider.overrideWithValue(true),
            accountProvider.overrideWith(
              () => _StaticAccountNotifier(
                AccountState(
                  accounts: [swAccount],
                  activeAccountUuid: swAccount.uuid,
                ),
              ),
            ),
          ],
          child: const MaterialApp(
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: Scaffold(body: BonsaiReceiveButton()),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('receive_quantum_safe_button')), findsOneWidget);
    });

    for (final kind in HardwareSignerKind.values) {
      testWidgets('BonsaiReceiveButton hides itself for ${kind.name} hardware account even when Bonsai is enabled', (tester) async {
        final hwAccount = AccountInfo(
          uuid: '00000000-0000-0000-0000-000000000002',
          name: kind.name,
          order: 0,
          isHardware: true,
          hardwareSignerKind: kind,
        );
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              bonsaiRegtestConfiguredProvider.overrideWithValue(true),
              accountProvider.overrideWith(
                () => _StaticAccountNotifier(
                  AccountState(
                    accounts: [hwAccount],
                    activeAccountUuid: hwAccount.uuid,
                  ),
                ),
              ),
            ],
            child: const MaterialApp(
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              home: Scaffold(body: BonsaiReceiveButton()),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('receive_quantum_safe_button')), findsNothing);
      });
    }
  });
}

class _StaticAccountNotifier extends AccountNotifier {
  _StaticAccountNotifier(this._state);
  final AccountState _state;

  @override
  Future<AccountState> build() async => _state;
}
