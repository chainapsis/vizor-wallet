import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/config/network_config.dart';
import '../../../providers/account_models.dart';
import '../../../rust/api/ledger.dart' as rust_ledger;
import '../../quantum_safe/quantum_safe_hardware.dart'
    show readBonsaiHardwareEnabled;
import '../ledger_capability.dart';
import '../ledger_error_codes.dart';
import '../widgets/ledger_device_app_prompt.dart' show ledgerZcashAppName;
import 'ledger_device_request.dart';
import 'ledger_mobile_ble_service.dart';

enum LedgerDeviceAppStatus { open, dashboard, locked, disconnected, other }

class LedgerDeviceAppSnapshot {
  const LedgerDeviceAppSnapshot({required this.status, this.version});

  final LedgerDeviceAppStatus status;
  final String? version;
}

abstract interface class LedgerAppReadinessDevice {
  Future<LedgerDeviceAppSnapshot> queryZcashApp();

  Future<LedgerDeviceAppSnapshot> requestOpenZcashApp();
}

enum LedgerAppReadinessPhase {
  idle,
  checkingDevice,
  confirmOpening,
  ready,
  failed,
}

enum LedgerAppReadinessFailure {
  busy,
  rejected,
  locked,
  disconnected,
  unsupportedVersion,
  unavailable,
}

class LedgerAppReadinessState {
  const LedgerAppReadinessState._({
    required this.phase,
    this.failure,
    this.error,
    this.version,
  });

  const LedgerAppReadinessState.idle()
    : this._(phase: LedgerAppReadinessPhase.idle);

  const LedgerAppReadinessState.inProgress(this.phase)
    : assert(
        phase != LedgerAppReadinessPhase.idle &&
            phase != LedgerAppReadinessPhase.ready &&
            phase != LedgerAppReadinessPhase.failed,
      ),
      failure = null,
      error = null,
      version = null;

  const LedgerAppReadinessState.ready(String version)
    : this._(phase: LedgerAppReadinessPhase.ready, version: version);

  const LedgerAppReadinessState.failed({
    required LedgerAppReadinessFailure failure,
    required LedgerAppReadinessException error,
  }) : this._(
         phase: LedgerAppReadinessPhase.failed,
         failure: failure,
         error: error,
       );

  final LedgerAppReadinessPhase phase;
  final LedgerAppReadinessFailure? failure;

  /// What failed; screens word it with `ledgerFailureGuidance`.
  final LedgerAppReadinessException? error;
  final String? version;
}

/// What a readiness check found, for display when there is no [cause].
enum LedgerAppReadinessReason { appNotVerified, openZcashApp, updateRequired }

class LedgerAppReadinessException implements Exception {
  const LedgerAppReadinessException(
    this.failure,
    this.message, {
    this.canReconnect = false,
    this.cause,
    this.reason,
    this.requiredVersion,
  });

  final LedgerAppReadinessFailure failure;
  final String message;

  /// Set by the checks that throw without a [cause].
  final LedgerAppReadinessReason? reason;

  /// The minimum app version, when [reason] is `updateRequired`.
  final String? requiredVersion;
  final bool canReconnect;

  /// The transport or device error this failure was classified from.
  final Object? cause;

  @override
  String toString() => message;
}

class LedgerAppReadinessController extends Notifier<LedgerAppReadinessState> {
  @override
  LedgerAppReadinessState build() => const LedgerAppReadinessState.idle();

  void update(LedgerAppReadinessState next) => state = next;
}

final ledgerAppReadinessStateProvider =
    NotifierProvider<LedgerAppReadinessController, LedgerAppReadinessState>(
      LedgerAppReadinessController.new,
    );

final ledgerAppReadinessDeviceForTransportProvider =
    Provider.family<LedgerAppReadinessDevice, LedgerConnectionTransport>(
      (ref, transport) => switch (transport) {
        LedgerConnectionTransport.usb => const _RustLedgerAppReadinessDevice(),
        LedgerConnectionTransport.bluetooth => _MobileLedgerAppReadinessDevice(
          ref.watch(ledgerMobileBleServiceProvider),
        ),
      },
    );

final ledgerAppReadinessDeviceProvider = Provider<LedgerAppReadinessDevice>((
  ref,
) {
  final transport =
      isLedgerMobilePlatform(ref.watch(ledgerTargetPlatformProvider))
      ? LedgerConnectionTransport.bluetooth
      : LedgerConnectionTransport.usb;
  return ref.watch(ledgerAppReadinessDeviceForTransportProvider(transport));
});

final ledgerAppReadinessServiceProvider = Provider<LedgerAppReadinessService>((
  ref,
) {
  return LedgerAppReadinessService(
    requests: ref.watch(ledgerDeviceRequestsProvider),
    device: ref.watch(ledgerAppReadinessDeviceProvider),
    onState: ref.read(ledgerAppReadinessStateProvider.notifier).update,
  );
});

final ledgerAppReadinessServiceForTransportProvider =
    Provider.family<LedgerAppReadinessService, LedgerConnectionTransport>(
      (ref, transport) => LedgerAppReadinessService(
        requests: ref.watch(ledgerDeviceRequestsProvider),
        device: ref.watch(
          ledgerAppReadinessDeviceForTransportProvider(transport),
        ),
        onState: ref.read(ledgerAppReadinessStateProvider.notifier).update,
      ),
    );

class LedgerAppReadinessService {
  LedgerAppReadinessService({
    LedgerDeviceRequests? requests,
    required LedgerAppReadinessDevice device,
    required void Function(LedgerAppReadinessState state) onState,
  }) : _requests = requests ?? LedgerDeviceRequests(),
       _device = device,
       _onState = onState;

  final LedgerDeviceRequests _requests;
  final LedgerAppReadinessDevice _device;
  final void Function(LedgerAppReadinessState state) _onState;

  /// A cached version can outlive the app on the device. Only poll the
  /// read-only app query, so a late reply can never start a payment.
  Future<String> waitForOpenApp() async {
    final check = _requests.capture();
    var expired = false;

    Future<String> poll() async {
      while (!expired) {
        check();
        try {
          final snapshot = await _device.queryZcashApp();
          check();
          if (snapshot.status == LedgerDeviceAppStatus.open) {
            return _requireOpenAndSupported(snapshot);
          }
        } catch (error) {
          check();
          final kind = classifyLedgerError(error);
          if (kind != LedgerFailureKind.transportLost &&
              kind != LedgerFailureKind.deviceLocked &&
              kind != LedgerFailureKind.wrongApp) {
            rethrow;
          }
        }
        if (!expired) {
          await Future<void>.delayed(const Duration(milliseconds: 500));
        }
      }
      throw TimeoutException('Ledger app readiness');
    }

    return poll().timeout(
      const Duration(seconds: 15),
      onTimeout: () {
        expired = true;
        check();
        throw TimeoutException('Ledger app readiness');
      },
    );
  }

  Future<String> ensureReady() async {
    final check = _requests.beginReadiness();
    _onState(
      const LedgerAppReadinessState.inProgress(
        LedgerAppReadinessPhase.checkingDevice,
      ),
    );

    try {
      var snapshot = await _device.queryZcashApp();
      check();
      if (snapshot.status == LedgerDeviceAppStatus.dashboard ||
          snapshot.status == LedgerDeviceAppStatus.other) {
        _onState(
          const LedgerAppReadinessState.inProgress(
            LedgerAppReadinessPhase.confirmOpening,
          ),
        );
        snapshot = await _device.requestOpenZcashApp();
        check();
      }

      final version = _requireOpenAndSupported(snapshot);
      _onState(LedgerAppReadinessState.ready(version));
      return version;
    } catch (error) {
      check(); // A cancelled/superseded request must not overwrite newer UI.
      final failure = _classifyError(error);
      _onState(
        LedgerAppReadinessState.failed(
          failure: failure.failure,
          error: failure,
        ),
      );
      throw failure;
    }
  }

  String _requireOpenAndSupported(LedgerDeviceAppSnapshot snapshot) {
    switch (snapshot.status) {
      case LedgerDeviceAppStatus.open:
        final version = snapshot.version;
        if (version == null) {
          throw const LedgerAppReadinessException(
            LedgerAppReadinessFailure.unavailable,
            'Vizor could not verify the Ledger Zcash app. Try again.', // l10n-ignore: exception text
            reason: LedgerAppReadinessReason.appNotVerified,
          );
        }
        try {
          requireSupportedLedgerAppVersion(version);
        } on UnsupportedError {
          throw const LedgerAppReadinessException(
            LedgerAppReadinessFailure.unsupportedVersion,
            'Update the Ledger Zcash app to version ' // l10n-ignore: exception text
            '$kMinimumLedgerZcashAppVersion or newer.',
            reason: LedgerAppReadinessReason.updateRequired,
            requiredVersion: kMinimumLedgerZcashAppVersion,
          );
        }
        return version;
      case LedgerDeviceAppStatus.dashboard:
      case LedgerDeviceAppStatus.other:
        throw const LedgerAppReadinessException(
          LedgerAppReadinessFailure.unavailable,
          'Open the Zcash app on your Ledger, then try again.', // l10n-ignore: exception text
          reason: LedgerAppReadinessReason.openZcashApp,
        );
      case LedgerDeviceAppStatus.locked:
        throw const LedgerAppReadinessException(
          LedgerAppReadinessFailure.locked,
          'Unlock your Ledger, then try again.', // l10n-ignore: exception text
        );
      case LedgerDeviceAppStatus.disconnected:
        throw const LedgerAppReadinessException(
          LedgerAppReadinessFailure.disconnected,
          'Reconnect and unlock your Ledger, then try again.', // l10n-ignore: exception text
          canReconnect: true,
        );
    }
  }

  LedgerAppReadinessException _classifyError(Object error) {
    if (error is LedgerAppReadinessException) return error;
    if (error is LedgerMobileException) {
      final failure = switch (error.failure) {
        LedgerMobileFailure.busy => LedgerAppReadinessFailure.busy,
        LedgerMobileFailure.pairingInvalid ||
        LedgerMobileFailure.pairingRejected ||
        LedgerMobileFailure.disconnected =>
          LedgerAppReadinessFailure.disconnected,
        LedgerMobileFailure.locked => LedgerAppReadinessFailure.locked,
        LedgerMobileFailure.rejected ||
        LedgerMobileFailure.cancelled => LedgerAppReadinessFailure.rejected,
        LedgerMobileFailure.permissionDenied ||
        LedgerMobileFailure.locationDisabled ||
        LedgerMobileFailure.bluetoothOff ||
        LedgerMobileFailure.wrongApp ||
        LedgerMobileFailure.unavailable =>
          LedgerAppReadinessFailure.unavailable,
      };
      return LedgerAppReadinessException(
        failure,
        error.message,
        canReconnect: error.failure == LedgerMobileFailure.disconnected,
        cause: error,
      );
    }
    final kind = classifyLedgerError(error);
    // Exception text for logs; the screens show `ledgerFailureGuidance`.
    final message = switch (kind) {
      LedgerFailureKind.usbPermission =>
        'Connect and unlock your Ledger over USB. If it is connected, install ' // l10n-ignore: exception text
            'the Ledger udev rules on Linux, then unplug and reconnect it.',
      LedgerFailureKind.userRejected =>
        'The request was rejected on your Ledger. Try again when ready.', // l10n-ignore: exception text
      LedgerFailureKind.cancelled =>
        'Ledger operation was cancelled.', // l10n-ignore: exception text
      LedgerFailureKind.deviceLocked =>
        'Unlock your Ledger, then try again.', // l10n-ignore: exception text
      LedgerFailureKind.transportLost =>
        'Reconnect and unlock your Ledger, then try again.', // l10n-ignore: exception text
      _ =>
        'Vizor could not prepare the Ledger Zcash app. Try again.', // l10n-ignore: exception text
    };
    return LedgerAppReadinessException(
      ledgerReadinessFailureFor(kind),
      message,
      cause: error,
    );
  }
}

/// Automatic mode tries the next transport only after `disconnected` or
/// `unavailable`. A refused request, a busy or stuck app, and signatures from
/// other keys fail the same way over any transport, so they never fall back.
LedgerAppReadinessFailure ledgerReadinessFailureFor(LedgerFailureKind kind) =>
    switch (kind) {
      LedgerFailureKind.userRejected ||
      LedgerFailureKind.cancelled ||
      LedgerFailureKind.hostRequestRejected ||
      LedgerFailureKind.signatureMismatch => LedgerAppReadinessFailure.rejected,
      LedgerFailureKind.deviceBusy ||
      LedgerFailureKind.appWrongState => LedgerAppReadinessFailure.busy,
      LedgerFailureKind.deviceLocked => LedgerAppReadinessFailure.locked,
      LedgerFailureKind.transportLost => LedgerAppReadinessFailure.disconnected,
      LedgerFailureKind.appUpdateRequired =>
        LedgerAppReadinessFailure.unsupportedVersion,
      LedgerFailureKind.usbPermission ||
      LedgerFailureKind.pinNotSet ||
      LedgerFailureKind.appNotInstalled ||
      LedgerFailureKind.wrongApp ||
      LedgerFailureKind.deviceInternalError ||
      LedgerFailureKind.unknownStatus ||
      LedgerFailureKind.capacityExceeded ||
      LedgerFailureKind.saplingUnsupported ||
      LedgerFailureKind.other => LedgerAppReadinessFailure.unavailable,
    };

class _RustLedgerAppReadinessDevice implements LedgerAppReadinessDevice {
  const _RustLedgerAppReadinessDevice();

  @override
  Future<LedgerDeviceAppSnapshot> queryZcashApp() async {
    final app = await rust_ledger.ledgerDeviceApp();
    return _snapshotFromRust(app);
  }

  @override
  Future<LedgerDeviceAppSnapshot> requestOpenZcashApp() async {
    final app = await rust_ledger.ledgerOpenZcashApp();
    return _snapshotFromRust(app);
  }

  LedgerDeviceAppSnapshot _snapshotFromRust(rust_ledger.LedgerDeviceApp app) {
    final zcashApp = ledgerZcashAppName(kZcashDefaultNetworkName);
    final status = switch (app.appName) {
      final name when name == zcashApp => LedgerDeviceAppStatus.open,
      // The testnet build of the app, which Ledger Bonsai testing on Regtest
      // also runs.
      'Zcash Test' when readBonsaiHardwareEnabled() =>
        LedgerDeviceAppStatus.open,
      'BOLOS' || 'OLOS' || 'OLOS\u0000' => LedgerDeviceAppStatus.dashboard,
      _ => LedgerDeviceAppStatus.other,
    };
    return LedgerDeviceAppSnapshot(status: status, version: app.appVersion);
  }
}

class _MobileLedgerAppReadinessDevice implements LedgerAppReadinessDevice {
  const _MobileLedgerAppReadinessDevice(this._mobile);

  final LedgerMobileBleService _mobile;

  @override
  Future<LedgerDeviceAppSnapshot> queryZcashApp() async {
    return _snapshot(await _mobile.currentApp());
  }

  @override
  Future<LedgerDeviceAppSnapshot> requestOpenZcashApp() async {
    return _snapshot(await _mobile.requestOpenZcashApp());
  }

  LedgerDeviceAppSnapshot _snapshot(LedgerMobileAppInfo app) {
    final status = switch (app.name) {
      'Zcash' => LedgerDeviceAppStatus.open,
      'BOLOS' || 'OLOS' || 'OLOS\u0000' => LedgerDeviceAppStatus.dashboard,
      _ => LedgerDeviceAppStatus.other,
    };
    return LedgerDeviceAppSnapshot(status: status, version: app.version);
  }
}
