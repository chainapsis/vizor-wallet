import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_rust_bridge/flutter_rust_bridge.dart'
    show AnyhowException;
import 'package:flutter_test/flutter_test.dart';
import 'package:zcash_wallet/src/core/config/rpc_endpoint_config.dart';
import 'package:zcash_wallet/src/core/config/bonsai_regtest.dart';
import 'package:zcash_wallet/src/features/quantum_safe/quantum_safe_hardware.dart';
import 'package:zcash_wallet/src/features/ledger/ledger_capability.dart';
import 'package:zcash_wallet/src/features/ledger/services/ledger_account_service.dart';
import 'package:zcash_wallet/src/features/ledger/services/ledger_app_readiness_service.dart';
import 'package:zcash_wallet/src/features/ledger/services/ledger_device_request.dart';
import 'package:zcash_wallet/src/features/ledger/services/ledger_mobile_ble_service.dart';
import 'package:zcash_wallet/src/providers/account_models.dart';
import 'package:zcash_wallet/src/providers/rpc_endpoint_provider.dart';
import 'package:zcash_wallet/src/rust/api/ledger.dart';
import 'package:zcash_wallet/src/rust/frb_generated.dart';

const _device = LedgerBleDevice(id: 'device', name: 'Ledger', model: 'Flex');

void main() {
  final api = _Api();
  setUpAll(() => RustLib.initMock(api: api));
  setUp(api.reset);

  ProviderContainer containerFor(
    String appVersion, {
    bool combined = false,
    TargetPlatform? platform,
    String network = 'main',
  }) {
    final container = ProviderContainer(
      overrides: [
        ledgerStaticCapabilityProvider.overrideWithValue(
          const LedgerCapability.supported(),
        ),
        ledgerTargetPlatformProvider.overrideWithValue(
          platform ??
              (combined ? TargetPlatform.macOS : TargetPlatform.android),
        ),
        bonsaiConfiguredProvider.overrideWithValue(combined),
        bonsaiHardwareEnabledProvider.overrideWithValue(combined),
        rpcEndpointProvider.overrideWith(() => _Endpoint(network)),
        ledgerMobileBleServiceProvider.overrideWithValue(_Mobile()),
        for (final transport in LedgerConnectionTransport.values)
          ledgerAppReadinessDeviceForTransportProvider(
            transport,
          ).overrideWithValue(_Ready(appVersion)),
      ],
    );
    addTearDown(container.dispose);
    return container;
  }

  /// Waits until the connector asks for the viewing key, then cancels so the
  /// test does not need a device to answer.
  Future<void> expectViewingKeyRequested(
    ProviderContainer container,
    Future<LedgerDeviceAccount> result,
  ) async {
    final settled = expectLater(result, throwsA(anything));
    await api.planRequested.future;
    container.read(ledgerDeviceRequestsProvider).cancel();
    api.completePlan();
    await settled;
  }

  for (final outcome in [
    'done',
    'cancelled',
    'rejected',
    'lateError',
    'truncated',
  ]) {
    test(
      'combined export $outcome never falls back to a viewing key request',
      () async {
        final container = containerFor(
          '3.13.0',
          combined: true,
          network: 'test',
        );
        final steps = <LedgerCombinedExportStep>[];
        final prepared = Completer<void>();
        container.listen(ledgerCombinedExportStepProvider, (_, next) {
          steps.add(next);
          if (next == LedgerCombinedExportStep.preparingAddress) {
            prepared.complete();
          }
        });
        final result = container.read(ledgerAccountConnectorProvider)(0);
        final checked = outcome == 'done'
            ? null
            : expectLater(result, throwsA(anything));
        if (outcome == 'rejected') {
          api.events.addError('ledger_status_6985: rejected');
        } else {
          api.events.add(const LedgerExportEvent());
          await prepared.future.timeout(const Duration(seconds: 3));
          if (outcome == 'cancelled') {
            container.read(ledgerDeviceRequestsProvider).cancel();
          }
          if (outcome == 'lateError') {
            api.events.addError('ledger_combined_export_unsupported');
          } else if (outcome != 'truncated') {
            api.events.add(
              LedgerExportEvent(
                account: LedgerAccountExport(
                  ufvk: 'approved',
                  seedFingerprint: Uint8List(32),
                  accountIndex: 0,
                  receiveKey: 'test-approval',
                ),
              ),
            );
          }
        }
        await api.events.close();
        if (checked != null) {
          await checked;
        } else {
          expect((await result).receiveKey, 'test-approval');
        }
        expect(steps, [
          LedgerCombinedExportStep.approving,
          if (outcome != 'rejected') LedgerCombinedExportStep.preparingAddress,
          LedgerCombinedExportStep.idle,
        ]);
        expect(api.exportedAppVersion, isNull);
        expect(
          container.read(ledgerCombinedExportStepProvider),
          LedgerCombinedExportStep.idle,
        );
      },
    );
  }

  for (final version in ['3.12.0', '3.12.1']) {
    for (final transport in LedgerConnectionTransport.values) {
      test(
        '$version ${transport.name} can finish with just a viewing key',
        () async {
          final usb = transport == LedgerConnectionTransport.usb;
          final container = containerFor(
            version,
            combined: true,
            network: 'regtest',
            platform: usb ? TargetPlatform.macOS : TargetPlatform.iOS,
          );
          api.unsupported = true;
          api.completePlan();
          final result = usb
              ? container.read(ledgerAccountConnectorProvider)(2)
              : container.read(ledgerBluetoothAccountConnectorProvider)(
                  2,
                  _device,
                );
          if (usb && version == '3.12.1') {
            api.events.addError(
              AnyhowException('ledger_combined_export_unsupported'),
            );
            await api.events.close();
          }
          final account = await result;
          expect(account.accountIndex, 2);
          expect(account.ufvk, 'ufvk');
          expect(account.receiveKey, isNull);
          expect(api.combinedCalls, version == '3.12.0' ? 0 : 1);
          expect(api.exportedAppVersion, usb ? version : null);
          expect(api.planRequested.isCompleted, !usb);
          expect(
            container.read(ledgerCombinedExportStepProvider),
            LedgerCombinedExportStep.idle,
          );
        },
      );
    }
  }

  test(
    'a replacement BLE connection cannot receive the fallback request',
    () async {
      final container = containerFor(
        '3.12.1',
        combined: true,
        network: 'regtest',
        platform: TargetPlatform.android,
      );
      final mobile = container.read(ledgerMobileBleServiceProvider) as _Mobile;
      api.unsupported = true;
      final result = container.read(ledgerBluetoothAccountConnectorProvider)(
        0,
        _device,
      );
      final checked = expectLater(
        result,
        throwsA(
          isA<LedgerMobileException>().having(
            (e) => e.failure,
            'failure',
            LedgerMobileFailure.disconnected,
          ),
        ),
      );
      await api.planRequested.future.timeout(const Duration(seconds: 3));
      mobile.connectedDeviceId = 'replacement';
      api.completePlan();
      await checked;
      expect(mobile.ufvkRequests, 0);
    },
  );

  test(
    'cancellation before an unsupported reply prevents another request',
    () async {
      final container = containerFor('3.12.1', combined: true, network: 'test');
      final result = container.read(ledgerAccountConnectorProvider)(0);
      final checked = expectLater(result, throwsA(anything));
      await Future<void>.delayed(Duration.zero);
      expect(api.events.hasListener, isTrue);
      container.read(ledgerDeviceRequestsProvider).cancel();
      api.events.addError('ledger_combined_export_unsupported');
      await api.events.close();
      await checked;
      expect(api.exportedAppVersion, isNull);
    },
  );

  for (final (platform, network) in [
    (TargetPlatform.iOS, 'regtest'),
    (TargetPlatform.android, 'regtest'),
    (TargetPlatform.macOS, 'regtest'),
    (TargetPlatform.macOS, 'test'),
  ]) {
    test(
      'combined BLE export on $platform ($network) carries the same approved key',
      () async {
        final container = containerFor(
          '3.13.0',
          combined: true,
          network: network,
          platform: platform,
        );
        final result = await container.read(
          ledgerBluetoothAccountConnectorProvider,
        )(0, _device);
        expect(api.bleNetwork, network);
        expect(result.transport, LedgerConnectionTransport.bluetooth);
        expect(result.receiveKey, 'ble-key');
        expect(result.device, _device);
        expect(api.planRequested.isCompleted, isFalse);
        expect(api.exportedAppVersion, isNull);
        expect(
          container.read(ledgerCombinedExportStepProvider),
          LedgerCombinedExportStep.idle,
        );
      },
    );
  }

  for (final platform in [TargetPlatform.windows, TargetPlatform.linux]) {
    test('Bonsai import on $platform requires USB', () async {
      final c = containerFor(
        '3.13.0',
        combined: true,
        network: 'regtest',
        platform: platform,
      );
      await expectLater(
        c.read(ledgerBluetoothAccountConnectorProvider)(0, _device),
        throwsUnsupportedError,
      );
      expect(api.combinedCalls, 0);
      expect(api.planRequested.isCompleted, isFalse);
    });
  }

  test(
    'macOS mainnet BLE only exports the viewing key for a custom index',
    () async {
      final c = containerFor(
        '3.13.0',
        combined: true,
        platform: TargetPlatform.macOS,
      );
      api.completePlan();
      final account = await c.read(ledgerBluetoothAccountConnectorProvider)(
        3,
        _device,
      );
      expect(account.accountIndex, 3);
      expect(account.receiveKey, isNull);
      expect(api.combinedCalls, 0);
      expect(api.planRequested.isCompleted, isTrue);
      expect(api.exportedAppVersion, isNull);
    },
  );

  test(
    'a hardware build keeps ordinary mainnet imports on the standard path',
    () async {
      final container = containerFor('3.13.0', combined: true);
      final result = await container.read(ledgerAccountConnectorProvider)(0);
      expect(result.receiveKey, isNull);
      expect(api.exportedAppVersion, '3.13.0');
    },
  );

  // 3.9.2 is already refused by readiness, which names the signing minimum.
  for (final version in ['3.9.2', '3.9.3', '3.11.3']) {
    for (final transport in LedgerConnectionTransport.values) {
      test('a new ${transport.name} account on $version is refused before the '
          'viewing-key request', () async {
        final container = containerFor(version);

        await expectLater(
          transport == LedgerConnectionTransport.usb
              ? container.read(ledgerAccountConnectorProvider)(0)
              : container.read(ledgerBluetoothAccountConnectorProvider)(
                  0,
                  _device,
                ),
          throwsA(
            isA<LedgerAppReadinessException>()
                .having(
                  (e) => e.failure,
                  'failure',
                  LedgerAppReadinessFailure.unsupportedVersion,
                )
                .having(
                  (e) => e.message,
                  'message',
                  'Update the Ledger Zcash app to version '
                      '$kMinimumLedgerZcashAppVersionForNewAccounts or newer.',
                ),
          ),
        );
        // Neither the Bluetooth plan nor the USB export was requested.
        expect(api.planRequested.isCompleted, isFalse);
      });
    }
  }

  test('a new USB account exports only from the app readiness saw', () async {
    final container = containerFor('3.12.0');
    final account = await container.read(ledgerAccountConnectorProvider)(0);
    // Rust rechecks this version on the export session before reading the key.
    expect(api.exportedAppVersion, '3.12.0');
    expect(account.appVersion, '3.12.0');
  });

  test('a new account on 3.12.0 goes on to the viewing-key request', () async {
    final container = containerFor('3.12.0');
    await expectViewingKeyRequested(
      container,
      container.read(ledgerBluetoothAccountConnectorProvider)(0, _device),
    );
  });

  test(
    'macOS verifies an existing Bonsai account over BLE without importing another key',
    () async {
      final c = containerFor('3.13.0', combined: true, network: 'test');
      api.completePlan();
      final verified = await c.read(
        ledgerBluetoothExistingAccountConnectorProvider,
      )(2, _device);
      expect(verified.accountIndex, 2);
      expect(verified.ufvk, 'ufvk');
      expect(verified.receiveKey, isNull);
      expect(api.combinedCalls, 0);
      expect(api.planRequested.isCompleted, isTrue);
    },
  );

  test('confirming an existing account still accepts 3.9.3', () async {
    final container = containerFor('3.9.3');
    await expectViewingKeyRequested(
      container,
      container.read(ledgerBluetoothExistingAccountConnectorProvider)(
        0,
        _device,
      ),
    );
  });
}

class _Api extends RustLibApi {
  late Completer<void> planRequested;
  late Completer<LedgerUfvkApduPlan> _plan;
  String? exportedAppVersion;

  late StreamController<LedgerExportEvent> events;

  @override
  Stream<LedgerExportEvent> crateApiLedgerLedgerExportAccountWithReceiveKey({
    required int accountIndex,
    required String network,
    required String appVersion,
  }) {
    combinedCalls++;
    return events.stream;
  }

  int combinedCalls = 0;
  String? bleNetwork;
  bool unsupported = false;

  @override
  Future<LedgerAccountExport> crateApiLedgerLedgerParseMobileUfvkResponses({
    required int accountIndex,
    required String network,
    required List<Uint8List> responses,
  }) async => LedgerAccountExport(
    ufvk: 'ufvk',
    seedFingerprint: Uint8List(32),
    accountIndex: accountIndex,
  );

  @override
  Stream<LedgerExportEvent>
  crateApiLedgerLedgerMobileExportAccountWithReceiveKey({
    required FutureOr<Uint8List> Function(LedgerApduCommand) exchange,
    required int accountIndex,
    required String network,
    required String appVersion,
  }) async* {
    combinedCalls++;
    bleNetwork = network;
    final reply = await exchange(
      LedgerApduCommand(cla: 0xe0, ins: 0x50, p1: 0, p2: 2, data: Uint8List(0)),
    );
    expect(reply, [0x90, 0]);
    if (unsupported) {
      throw AnyhowException('ledger_combined_export_unsupported');
    }
    yield const LedgerExportEvent();
    yield LedgerExportEvent(
      account: LedgerAccountExport(
        ufvk: 'approved',
        seedFingerprint: Uint8List(32),
        accountIndex: accountIndex,
        receiveKey: 'ble-key',
      ),
    );
  }

  void reset() {
    combinedCalls = 0;
    bleNetwork = null;
    unsupported = false;
    events = StreamController<LedgerExportEvent>();
    planRequested = Completer<void>();
    _plan = Completer<LedgerUfvkApduPlan>();
    exportedAppVersion = null;
  }

  void completePlan() {
    final command = LedgerApduCommand(
      cla: 0,
      ins: 0,
      p1: 0,
      p2: 0,
      data: Uint8List(0),
    );
    _plan.complete(LedgerUfvkApduPlan(first: command, continuation: command));
  }

  @override
  Future<LedgerUfvkApduPlan> crateApiLedgerLedgerBuildUfvkApduPlan({
    required String network,
    required int accountIndex,
  }) {
    planRequested.complete();
    return _plan.future;
  }

  @override
  Future<LedgerAccountExport> crateApiLedgerLedgerExportAccount({
    required int accountIndex,
    required String network,
    required String appVersion,
  }) async {
    exportedAppVersion = appVersion;
    return LedgerAccountExport(
      ufvk: 'ufvk',
      seedFingerprint: Uint8List(0),
      accountIndex: accountIndex,
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Ready implements LedgerAppReadinessDevice {
  _Ready(this.version);

  final String version;

  @override
  Future<LedgerDeviceAppSnapshot> queryZcashApp() async =>
      LedgerDeviceAppSnapshot(
        status: LedgerDeviceAppStatus.open,
        version: version,
      );

  @override
  Future<LedgerDeviceAppSnapshot> requestOpenZcashApp() =>
      throw UnimplementedError();
}

class _Mobile implements LedgerMobileBleService {
  @override
  String connectedDeviceId = _device.id;
  int ufvkRequests = 0;
  @override
  Future<List<Uint8List>> exchangeApdus(
    List<LedgerApduCommand> commands,
  ) async {
    expect(commands.single.p2, 2);
    return [
      Uint8List.fromList([0x90, 0]),
    ];
  }

  @override
  Future<List<Uint8List>> exchangeUfvk(LedgerUfvkApduPlan plan) async {
    ufvkRequests++;
    return [];
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Endpoint extends RpcEndpointNotifier {
  _Endpoint(this.network);
  final String network;
  @override
  RpcEndpointConfig build() => defaultRpcEndpointConfig(network);
}
