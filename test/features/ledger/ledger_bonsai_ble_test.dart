import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zcash_wallet/src/features/ledger/services/ledger_bonsai_ble.dart';
import 'package:zcash_wallet/src/features/ledger/services/ledger_mobile_ble_service.dart';
import 'package:zcash_wallet/src/rust/api/ledger.dart';
import 'package:zcash_wallet/src/features/ledger/services/ledger_receive_progress.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('com.zcash.wallet/ledger_mobile');
  const device = LedgerBleDevice(id: 'device', name: 'Ledger', model: 'Nano X');
  final command = LedgerApduCommand(
    cla: 0xe0,
    ins: 0x58,
    p1: 2,
    p2: 0,
    data: Uint8List(0),
  );
  late MethodChannelLedgerMobileBleService service;
  late int packets;
  late bool fail;
  setUp(() async {
    packets = 0;
    fail = false;
    service = MethodChannelLedgerMobileBleService();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          if (call.method != 'exchangeApdus') return null;
          packets++;
          final args = call.arguments as Map;
          expect(args['bonsaiPacket'], true);
          expect(args['commands'], hasLength(1));
          if (fail) throw PlatformException(code: 'disconnected');
          return [
            Uint8List.fromList([42, 0x90, 0]),
          ];
        });
    await service.connect(device);
  });
  tearDown(() async {
    await service.disconnect();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });
  test(
    'streams one packet with status and closes the callback after return',
    () async {
      final ble = LedgerBonsaiBle(service, () {});
      expect(await ble.run(() => ble.exchange(command)), [42, 0x90, 0]);
      expect(await ble.exchange(command), isEmpty);
      expect(packets, 1);
    },
  );
  test(
    'Ledger Receive advances when Rust starts reading the approved key',
    () async {
      final steps = <LedgerReceiveStep>[];
      final ble = LedgerBonsaiBle(service, () {}, onReceiveStep: steps.add);
      await ble.run(() async {
        for (final ins in [0x60, 0x61, 0x62]) {
          await ble.exchange(
            LedgerApduCommand(
              cla: command.cla,
              ins: ins,
              p1: 0,
              p2: 0,
              data: Uint8List(0),
            ),
          );
        }
      });
      expect(steps, [LedgerReceiveStep.approving, LedgerReceiveStep.preparing]);
    },
  );
  test('reconnecting the same device cannot resume an old signature', () async {
    final ble = LedgerBonsaiBle(service, () {});
    await expectLater(
      ble.run(() async {
        await service.disconnect();
        await service.connect(device);
        expect(await ble.exchange(command), isEmpty);
      }),
      throwsA(isA<LedgerMobileException>()),
    );
    expect(packets, 0);
  });
  test(
    'a failed packet preserves the transport error and prevents replay',
    () async {
      final ble = LedgerBonsaiBle(service, () {});
      fail = true;
      await expectLater(
        ble.run(() async {
          expect(await ble.exchange(command), isEmpty);
          expect(await ble.exchange(command), isEmpty);
          throw StateError('empty response');
        }),
        throwsA(isA<LedgerMobileException>()),
      );
      expect(packets, 1);
    },
  );
  test('cancellation blocks further packets and reaches the UI', () async {
    var cancelled = false;
    final error = StateError('cancelled');
    final ble = LedgerBonsaiBle(service, () {
      if (cancelled) throw error;
    });
    await expectLater(
      ble.run(() async {
        cancelled = true;
        expect(await ble.exchange(command), isEmpty);
      }),
      throwsA(same(error)),
    );
    expect(packets, 0);
  });
}
