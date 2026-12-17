import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zcash_wallet/src/core/l10n/app_language.dart';
import 'package:zcash_wallet/src/core/theme/app_theme.dart';
import 'package:zcash_wallet/src/features/ledger/ledger_capability.dart';
import 'package:zcash_wallet/src/features/ledger/services/ledger_app_readiness_service.dart';
import 'package:zcash_wallet/src/features/ledger/services/ledger_bonsai_ble.dart';
import 'package:zcash_wallet/src/features/ledger/services/ledger_signing_service.dart';
import 'package:zcash_wallet/src/features/ledger/services/ledger_device_selection.dart';
import 'package:zcash_wallet/src/features/ledger/services/ledger_mobile_ble_service.dart';
import 'package:zcash_wallet/src/features/ledger/widgets/ledger_bonsai_host.dart';
import 'package:zcash_wallet/src/features/ledger/widgets/ledger_bonsai_progress_panel.dart';
import 'package:zcash_wallet/src/providers/account_provider.dart';
import 'package:zcash_wallet/src/providers/app_security_provider.dart';
import 'package:zcash_wallet/src/providers/rpc_endpoint_provider.dart';

import 'ledger_device_selection_test.dart' show pumpFrames;
import 'ledger_pairing_recovery_test.dart' as fixture;

void main() {
  for (final discovery in [true, false]) {
    test(
      'mainnet refuses Bonsai before connecting (discovery=$discovery)',
      () async {
        final c = ProviderContainer(
          overrides: [
            rpcEndpointProvider.overrideWith(fixture.FakeRpc.new),
            ledgerStaticCapabilityProvider.overrideWithValue(
              const LedgerCapability.supported(),
            ),
          ],
        );
        addTearDown(c.dispose);
        await expectLater(
          c
              .read(ledgerBonsaiTransportProvider)
              .run<void>(
                'a',
                (_, _) async =>
                    fail('Must not request Ledger keys or signatures'),
                discovery: discovery,
              )
              .timeout(const Duration(seconds: 2)),
          throwsUnsupportedError,
        );
      },
    );
    for (final transport in [...LedgerConnectionTransport.values, null]) {
      testWidgets(
        'macOS Bonsai ${discovery ? "key request" : "signing"} with ${transport?.name ?? "cancel"}',
        (tester) async {
          final ble = fixture.FakeBle();
          final accounts = fixture.FakeAccounts(
            initial: fixture.account.copyWith(
              ledgerDeviceId: fixture.device.id,
            ),
          );
          final checks = <LedgerConnectionTransport>[];
          final c = ProviderContainer(
            overrides: [
              rpcEndpointProvider.overrideWith(
                () => fixture.FakeRpc("regtest"),
              ),
              ledgerStaticCapabilityProvider.overrideWithValue(
                const LedgerCapability.supported(),
              ),
              ledgerTargetPlatformProvider.overrideWithValue(
                TargetPlatform.macOS,
              ),
              ledgerMobileBleServiceProvider.overrideWithValue(ble),
              appSecurityProvider.overrideWith(fixture.FakeSecurity.new),
              accountProvider.overrideWith(() => accounts),
              ledgerRustOperationCancellerProvider.overrideWithValue(
                () async {},
              ),
              for (final t in LedgerConnectionTransport.values)
                ledgerAppReadinessDeviceForTransportProvider(
                  t,
                ).overrideWithValue(_Ready(() => checks.add(t))),
            ],
          );
          addTearDown(c.dispose);
          await tester.pumpWidget(
            UncontrolledProviderScope(
              container: c,
              child: MaterialApp(
                localizationsDelegates: appLocalizationsDelegates,
                builder: (_, child) => AppTheme(
                  data: AppThemeData.light,
                  child: LedgerBonsaiHost(child: child!),
                ),
                home: Scaffold(
                  body: discovery
                      ? const SizedBox.shrink()
                      : Center(
                          child: LedgerBonsaiSigningModal(
                            accountUuid: 'a',
                            progress: null,
                            onCancel: () {},
                          ),
                        ),
                ),
              ),
            ),
          );
          var calls = 0;
          final result = c
              .read(ledgerBonsaiTransportProvider)
              .run(
                'a',
                (version, session) async {
                  calls++;
                  session?.requireCurrent();
                  return (version, session?.mobile);
                },
                discovery: discovery,
                inlinePicker: !discovery,
              );
          final settled = expectLater(
            result,
            transport == null
                ? throwsA(
                    isA<LedgerMobileException>().having(
                      (e) => e.failure,
                      'failure',
                      LedgerMobileFailure.cancelled,
                    ),
                  )
                : completion((
                    '3.13.0',
                    transport == LedgerConnectionTransport.bluetooth
                        ? ble
                        : null,
                  )),
          );
          await pumpFrames(tester);
          expect(checks, isEmpty);
          expect(calls, 0);
          expect(ble.calls, isEmpty);
          expect(find.text('USB'), findsOneWidget);
          expect(
            DefaultTextStyle.of(
              tester.element(find.text('USB')),
            ).style.decoration,
            isNot(TextDecoration.underline),
          );
          expect(find.text('Bluetooth'), findsOneWidget);
          if (transport == null) {
            await tester.tap(find.text('Cancel'));
          } else {
            await tester.tap(
              find.byKey(ValueKey('ledger_choose_${transport.name}')),
            );
            if (transport == LedgerConnectionTransport.bluetooth) {
              await pumpFrames(tester);
              await tester.tap(find.text('Ledger Flex'));
            }
          }
          await pumpFrames(tester);
          expect(c.read(ledgerDeviceSelectionProvider), isNull);
          expect(calls, transport == null ? 0 : 1);
          expect(checks, [?transport]);
          await settled;
        },
      );
    }
  }
}

class _Ready implements LedgerAppReadinessDevice {
  _Ready(this.queried);
  final VoidCallback queried;
  @override
  Future<LedgerDeviceAppSnapshot> queryZcashApp() async {
    queried();
    return const LedgerDeviceAppSnapshot(
      status: LedgerDeviceAppStatus.open,
      version: '3.13.0',
    );
  }

  @override
  Future<LedgerDeviceAppSnapshot> requestOpenZcashApp() =>
      throw UnimplementedError();
}
