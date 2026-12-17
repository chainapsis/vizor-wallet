import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_rust_bridge/flutter_rust_bridge.dart'
    show AnyhowException;

import '../../../core/config/bonsai_regtest.dart';
import '../../../providers/account_provider.dart';
import '../../../providers/rpc_endpoint_provider.dart';
import '../../../rust/api/ledger.dart' as rust_ledger;
import '../../quantum_safe/quantum_safe_hardware.dart';
import '../ledger_capability.dart';
import '../ledger_onboarding_policy.dart';
import 'ledger_app_readiness_service.dart';
import 'ledger_device_request.dart';
import 'ledger_bonsai_ble.dart';
import 'ledger_mobile_ble_service.dart';

class LedgerDeviceAccount {
  const LedgerDeviceAccount({
    required this.ufvk,
    required this.seedFingerprint,
    required this.accountIndex,
    required this.appVersion,
    this.transport = LedgerConnectionTransport.usb,
    this.device,
    this.receiveKey,
  });

  final String ufvk;
  final List<int> seedFingerprint;
  final int accountIndex;
  final String appVersion;
  final LedgerConnectionTransport transport;
  final LedgerBleDevice? device;
  final String? receiveKey;
}

enum LedgerCombinedExportStep { idle, approving, preparingAddress }

final ledgerCombinedExportStepProvider =
    NotifierProvider<LedgerCombinedExportProgress, LedgerCombinedExportStep>(
      LedgerCombinedExportProgress.new,
    );

class LedgerCombinedExportProgress extends Notifier<LedgerCombinedExportStep> {
  @override
  LedgerCombinedExportStep build() => LedgerCombinedExportStep.idle;
  void update(LedgerCombinedExportStep value) => state = value;
}

Future<rust_ledger.LedgerAccountExport?> _combinedExport(
  Ref ref,
  int accountIndex,
  String network,
  String appVersion,
  void Function() check,
  LedgerBonsaiBle? ble,
) async {
  final progress = ref.read(ledgerCombinedExportStepProvider.notifier);
  var receivedEvent = false;
  progress.update(LedgerCombinedExportStep.approving);
  try {
    rust_ledger.LedgerAccountExport? result;
    final events = ble == null
        ? rust_ledger.ledgerExportAccountWithReceiveKey(
            accountIndex: accountIndex,
            network: network,
            appVersion: appVersion,
          )
        : rust_ledger.ledgerMobileExportAccountWithReceiveKey(
            exchange: ble.exchange,
            accountIndex: accountIndex,
            network: network,
            appVersion: appVersion,
          );
    await for (final event in events) {
      check();
      receivedEvent = true;
      if (event.account == null) {
        progress.update(LedgerCombinedExportStep.preparingAddress);
      } else {
        result = event.account;
      }
    }
    check();
    if (result == null ||
        result.receiveKey == null ||
        result.accountIndex != accountIndex) {
      throw StateError('Incomplete Ledger account export');
    }
    return result;
  } catch (error) {
    // Rust emits this exact marker only for 0x6B00 on the initial GET_VK.
    // Never ask for another approval after rejection or a partial transfer.
    final message = error is AnyhowException ? error.message : error;
    if (message != 'ledger_combined_export_unsupported' || receivedEvent) {
      rethrow;
    }
    check();
    return null;
  } finally {
    if (ref.mounted) progress.update(LedgerCombinedExportStep.idle);
  }
}

typedef LedgerAccountConnector =
    Future<LedgerDeviceAccount> Function(int accountIndex);
typedef LedgerBluetoothAccountConnector =
    Future<LedgerDeviceAccount> Function(
      int accountIndex,
      LedgerBleDevice device,
    );

typedef LedgerAccountImporter =
    Future<void> Function({
      required String name,
      required LedgerDeviceAccount account,
      required int birthdayHeight,
      required String profilePictureId,
    });

final ledgerAccountConnectorProvider = Provider<LedgerAccountConnector>((ref) {
  return (accountIndex) => _connectLedgerAccount(
    ref,
    accountIndex: accountIndex,
    transport: LedgerConnectionTransport.usb,
    newAccount: true,
  );
});

final ledgerBluetoothAccountConnectorProvider =
    Provider<LedgerBluetoothAccountConnector>((ref) {
      return (accountIndex, device) => _connectLedgerAccount(
        ref,
        accountIndex: accountIndex,
        transport: LedgerConnectionTransport.bluetooth,
        bluetoothDevice: device,
        newAccount: true,
      );
    });

/// Reads an account Vizor already holds, e.g. to confirm that a different
/// Bluetooth Ledger carries it. Unlike connecting a new account, this accepts
/// every app version that can still sign.
final ledgerBluetoothExistingAccountConnectorProvider =
    Provider<LedgerBluetoothAccountConnector>((ref) {
      return (accountIndex, device) => _connectLedgerAccount(
        ref,
        accountIndex: accountIndex,
        transport: LedgerConnectionTransport.bluetooth,
        bluetoothDevice: device,
        newAccount: false,
      );
    });

const _newAccountUpdateRequired = LedgerAppReadinessException(
  LedgerAppReadinessFailure.unsupportedVersion,
  'Update the Ledger Zcash app to version ' // l10n-ignore: exception text
  '$kMinimumLedgerZcashAppVersionForNewAccounts or newer.',
  reason: LedgerAppReadinessReason.updateRequired,
  requiredVersion: kMinimumLedgerZcashAppVersionForNewAccounts,
);

Future<LedgerDeviceAccount> _connectLedgerAccount(
  Ref ref, {
  required int accountIndex,
  required LedgerConnectionTransport transport,
  required bool newAccount,
  LedgerBleDevice? bluetoothDevice,
}) async {
  final check = ref.read(ledgerDeviceRequestsProvider).capture();
  if (!isLedgerOnboardingAccountIndexValid(accountIndex)) {
    throw Exception(kLedgerOnboardingAccountIndexError);
  }
  final capability = ref.watch(ledgerStaticCapabilityProvider);
  final networkName = ref.watch(
    rpcEndpointProvider.select((endpoint) => endpoint.networkName),
  );
  capability.requireSupported();
  // Desktop Bonsai import still uses USB. Pairing an existing account
  // verifies its viewing key and does not run combined account export.
  if (transport == LedgerConnectionTransport.bluetooth &&
      (!ledgerSupportsBluetooth(ref.read(ledgerTargetPlatformProvider)) ||
          (newAccount &&
              networkName != 'main' &&
              !isLedgerMobilePlatform(
                ref.read(ledgerTargetPlatformProvider),
              )))) {
    throw UnsupportedError('Connect your Ledger over USB on this platform.');
  }
  final String appVersion;
  try {
    appVersion = await ref
        .read(ledgerAppReadinessServiceForTransportProvider(transport))
        .ensureReady();
  } on LedgerAppReadinessException catch (error) {
    // Readiness names the signing minimum, which a new account does not meet.
    if (newAccount &&
        error.failure == LedgerAppReadinessFailure.unsupportedVersion) {
      throw _newAccountUpdateRequired;
    }
    rethrow;
  }
  check();
  // Refuse before asking the device to share a viewing key.
  if (newAccount && !ledgerAppVersionAllowsNewAccounts(appVersion)) {
    throw _newAccountUpdateRequired;
  }
  final mobile = transport == LedgerConnectionTransport.bluetooth
      ? ref.read(ledgerMobileBleServiceProvider)
      : null;
  final combined =
      newAccount &&
      networkName != 'main' &&
      ledgerCanRequestBonsaiKey(appVersion) &&
      ref.read(bonsaiConfiguredProvider) &&
      ref.read(bonsaiHardwareEnabledProvider);

  Future<rust_ledger.LedgerAccountExport> export(LedgerBonsaiBle? ble) async {
    if (combined) {
      final result = await _combinedExport(
        ref,
        accountIndex,
        networkName,
        appVersion,
        check,
        ble,
      );
      if (result != null) return result;
    }
    check();
    if (mobile != null) {
      return _exportMobileAccount(
        check: ble?.requireCurrent ?? check,
        mobile: mobile,
        accountIndex: accountIndex,
        networkName: networkName,
      );
    }
    return rust_ledger.ledgerExportAccount(
      accountIndex: accountIndex,
      network: networkName,
      appVersion: appVersion,
    );
  }

  final ble = mobile != null && combined
      ? LedgerBonsaiBle(mobile, check)
      : null;
  final account = ble == null
      ? await export(null)
      : await ble.run(() => export(ble));
  check();
  return LedgerDeviceAccount(
    ufvk: account.ufvk,
    seedFingerprint: account.seedFingerprint,
    accountIndex: account.accountIndex,
    appVersion: appVersion,
    transport: transport,
    device: bluetoothDevice,
    receiveKey: account.receiveKey,
  );
}

Future<rust_ledger.LedgerAccountExport> _exportMobileAccount({
  required void Function() check,
  required LedgerMobileBleService mobile,
  required int accountIndex,
  required String networkName,
}) async {
  final plan = await rust_ledger.ledgerBuildUfvkApduPlan(
    network: networkName,
    accountIndex: accountIndex,
  );
  check();
  final responses = await mobile.exchangeUfvk(plan);
  check();
  return rust_ledger.ledgerParseMobileUfvkResponses(
    accountIndex: accountIndex,
    network: networkName,
    responses: responses,
  );
}

final ledgerAccountImporterProvider = Provider<LedgerAccountImporter>((ref) {
  return ({
    required name,
    required account,
    required birthdayHeight,
    required profilePictureId,
  }) {
    return ref
        .read(accountProvider.notifier)
        .importLedgerAccount(
          name: name,
          ufvk: account.ufvk,
          seedFingerprint: account.seedFingerprint,
          zip32Index: account.accountIndex,
          birthdayHeight: birthdayHeight,
          profilePictureId: profilePictureId,
          hardwareReceiveKey: account.receiveKey,
          connectionTransport: account.transport,
          ledgerDeviceId: account.device?.id,
          ledgerDeviceName: account.device?.name,
          ledgerDeviceModel: account.device?.model,
        );
  };
});
