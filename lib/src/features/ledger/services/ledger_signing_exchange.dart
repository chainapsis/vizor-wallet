import 'dart:typed_data';

import '../../../rust/api/ledger.dart' as rust_ledger;
import '../ledger_capability.dart';
import '../ledger_error_codes.dart';
import 'ledger_mobile_ble_service.dart';

typedef LedgerDeviceAccountResponseValidator =
    Future<void> Function({
      required List<int> expectedPublicKey,
      required List<int> response,
    });

/// A device reply to Ironwood transaction data, before a signature was requested.
class LedgerIronwoodDataRejected implements Exception {
  const LedgerIronwoodDataRejected(this.message);
  final String message;
  @override
  String toString() => message;
}

/// BLE stops at the first failed APDU. Match that reply to the command actually
/// sent, and require every earlier exchange to be successful transaction data.
bool ledgerRejectedIronwoodData(
  List<rust_ledger.LedgerApduCommand> commands,
  List<Uint8List> responses,
) {
  if (responses.isEmpty || responses.length > commands.length) return false;
  for (var i = 0; i < responses.length; i++) {
    final command = commands[i];
    final response = responses[i];
    if (command.cla != 0xe0 ||
        !const {0x52, 0x53, 0x54, 0x56, 0x58}.contains(command.ins) ||
        response.length < 2) {
      return false;
    }
    final status = response[response.length - 2] << 8 | response.last;
    if (status != 0x9000) {
      return i == responses.length - 1 &&
          command.ins == 0x58 &&
          status == 0x6a80;
    }
  }
  return false;
}

/// Both payment and voting signers verify the connected account before the
/// first transaction byte. Keeping the probe separate from the PCZT exchange
/// is essential: checking it after exchanging the whole plan is too late.
Future<List<Uint8List>> exchangeLedgerSigningPlan({
  required LedgerMobileBleService mobile,
  required rust_ledger.LedgerPcztApduPlan plan,
  required void Function() check,
  required void Function(String) progress,
  String? appVersion,
  LedgerDeviceAccountResponseValidator validateDeviceAccount =
      rust_ledger.ledgerValidateDeviceAccountResponse,
}) async {
  check();
  final probeResponses = await mobile.exchangeApdus([
    plan.deviceAccountKeyRequest,
  ]);
  check();
  if (probeResponses.length != 1) {
    throw StateError('Ledger account-key response is missing or unexpected.');
  }
  await validateDeviceAccount(
    expectedPublicKey: plan.expectedDevicePublicKey,
    response: probeResponses.single,
  );
  check();

  var reviewing = false;
  void report(String phase) {
    reviewing = phase == 'reviewing';
    progress(phase);
  }

  try {
    final List<Uint8List> responses;
    if (mobile is LedgerProgressBleService) {
      responses = await (mobile as LedgerProgressBleService)
          .exchangeApdusWithProgress(plan.commands, report);
    } else {
      // Custom transports without native events cannot claim review is visible.
      progress('sending');
      responses = await mobile.exchangeApdus(plan.commands);
    }
    // Some transports return the failed APDU instead of throwing it. Refine
    // only a review-packet Deny, after every preceding response succeeded.
    for (var i = 0; i < responses.length && i < plan.commands.length; i++) {
      final response = responses[i];
      if (response.length < 2) break;
      final status = response[response.length - 2] << 8 | response.last;
      if (status == 0x9000) continue;
      final command = plan.commands[i];
      if (command.cla == 0xe0 &&
          const {0x56, 0x58}.contains(command.ins) &&
          command.p2 == 1 &&
          const {0x5501, 0x6985}.contains(status) &&
          ledgerDefersOutputRefusal(appVersion)) {
        throw ledgerSigningError(
          StateError(
            'ledger_status_${status.toRadixString(16).padLeft(4, '0')}: Device refused review',
          ),
          appVersion: appVersion,
          reviewing: true,
        );
      }
      break;
    }
    progress('finishing');
    return responses;
  } catch (error, stack) {
    Error.throwWithStackTrace(
      ledgerSigningError(error, appVersion: appVersion, reviewing: reviewing),
      stack,
    );
  }
}
