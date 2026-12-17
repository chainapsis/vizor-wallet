import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../providers/rpc_endpoint_provider.dart';
import '../../../rust/api/ledger.dart' as rust;
import '../ledger_capability.dart';
import 'ledger_app_readiness_service.dart';
import 'ledger_connection_service.dart';
import 'ledger_device_request.dart';
import 'ledger_device_selection.dart';
import 'ledger_mobile_ble_service.dart';
import 'ledger_receive_progress.dart';
import 'ledger_signing_status_gate.dart';

/// A Rust stream must never continue on a replacement BLE connection. Report
/// the transport error to the initiating UI after Rust releases its resources.
class LedgerBonsaiBle {
  LedgerBonsaiBle(this.mobile, this.check, {this.onReceiveStep})
    : _id = mobile.connectedDeviceId,
      _epoch = _connectionEpoch(mobile);
  static int? _connectionEpoch(LedgerMobileBleService service) =>
      service is MethodChannelLedgerMobileBleService
      ? service.connectionEpoch
      : null;

  final void Function(LedgerReceiveStep)? onReceiveStep;
  final int? _epoch;
  final LedgerMobileBleService mobile;
  final void Function() check;
  final String? _id;
  Object? _error;
  bool _closed = false;

  void requireCurrent() {
    check();
    if (_closed ||
        _error != null ||
        _id == null ||
        _connectionEpoch(mobile) != _epoch ||
        mobile.connectedDeviceId != _id) {
      throw const LedgerMobileException(
        LedgerMobileFailure.disconnected,
        'Ledger disconnected.',
      );
    }
  }

  Future<Uint8List> exchange(rust.LedgerApduCommand command) async {
    try {
      requireCurrent();
      // Rust requests top leaves only after key setup has been approved.
      // See INS_BONSAI_KEY_SETUP and INS_BONSAI_TOP_LEAVES in ledger/bonsai.rs.
      if (command.ins == 0x60) onReceiveStep?.call(LedgerReceiveStep.approving);
      if (command.ins == 0x61) onReceiveStep?.call(LedgerReceiveStep.preparing);
      final transport = mobile;
      final response = transport is MethodChannelLedgerMobileBleService
          ? await transport.exchangeBonsaiPacket(command)
          : (await transport.exchangeApdus([command])).single;
      requireCurrent();
      return response;
    } catch (error) {
      _error ??= error;
      // Rust treats an empty response as a failed exchange, never as approval.
      return Uint8List(0);
    }
  }

  Future<T> run<T>(Future<T> Function() action) async {
    try {
      requireCurrent();
      final value = await action();
      if (_error case final error?) throw error;
      return value;
    } catch (error) {
      throw _error ?? error;
    } finally {
      _closed = true;
    }
  }
}

typedef LedgerBonsaiAction<T> =
    Future<T> Function(String version, LedgerBonsaiBle? ble);

/// Select and verify the account before requesting any PQ keys or signatures.
final ledgerBonsaiTransportProvider = Provider(
  (ref) => LedgerBonsaiTransport(ref),
);

class LedgerBonsaiTransport {
  LedgerBonsaiTransport(this.ref);
  final Ref ref;
  Future<T> run<T>(
    String account,
    LedgerBonsaiAction<T> action, {
    bool discovery = false,
    bool inlinePicker = false,
    void Function()? checkCancelled,
  }) async {
    ref.read(ledgerStaticCapabilityProvider).requireSupported();
    if (!ledgerSupportsBonsaiNetwork(
      ref.read(rpcEndpointProvider).networkName,
    )) {
      throw UnsupportedError('Ledger Bonsai unavailable on this network');
    }
    final check = ref.read(ledgerDeviceRequestsProvider).capture();
    final report = discovery ? LedgerReceiveController.reporter(account) : null;
    Future<T> request(String version, LedgerBonsaiBle? ble) async {
      report?.call(LedgerReceiveStep.approving);
      final result = await action(version, ble);
      report?.call(LedgerReceiveStep.preparing);
      return result;
    }

    final platform = ref.read(ledgerTargetPlatformProvider);
    if (!ledgerSupportsBluetooth(platform)) {
      final String version;
      if (discovery) {
        final app = await rust.ledgerDeviceApp();
        check();
        // Do not interpret the dashboard or another app's version as Zcash.
        if (app.appName != kLedgerZcashTestAppName) {
          throw const LedgerAppReadinessException(
            LedgerAppReadinessFailure.unavailable,
            'Open $kLedgerZcashTestAppName', // l10n-ignore: exception text
            reason: LedgerAppReadinessReason.openZcashApp,
          );
        }
        version = app.appVersion;
      } else {
        version = await ref
            .read(ledgerAppReadinessServiceProvider)
            .waitForOpenApp(checkCancelled: checkCancelled);
      }
      check();
      return request(version, null);
    }
    final gate = ref.read(ledgerMobileSigningStatusGateProvider);
    final connection = ref.read(ledgerConnectionServiceProvider);
    // The picker checks the app on the chosen connection before handing it
    // to us. Never probe USB while the user is choosing or using Bluetooth.
    String verifiedVersion() {
      check();
      checkCancelled?.call();
      final version = ref.read(ledgerAppReadinessStateProvider).version;
      if (version == null) throw StateError('Ledger app not verified');
      return version;
    }

    return LedgerConnectionScope(useBonsaiPicker: !inlinePicker).run(
      () => connection.run(
        accountUuid: account,
        usb: () {
          if (!ledgerSupportsUsb(platform)) {
            throw UnsupportedError('Ledger USB unavailable on mobile');
          }
          return request(verifiedVersion(), null);
        },
        bluetooth: (mobile) async {
          final version = verifiedVersion();
          final ble = LedgerBonsaiBle(mobile, check, onReceiveStep: report);
          return gate.run(() => ble.run(() => request(version, ble)));
        },
      ),
    );
  }
}
