import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/storage/wallet_paths.dart';
import '../../../providers/rpc_endpoint_provider.dart';
import '../../../rust/api/ledger.dart' as rust_ledger;
import '../../../rust/wallet/ledger.dart' show LedgerAppSupport;
import '../ledger_capability.dart';
import '../ledger_error_codes.dart';
import 'ledger_app_readiness_service.dart';
import 'ledger_connection_service.dart';
import 'ledger_device_request.dart';
import 'ledger_mobile_ble_service.dart';
import 'ledger_signing_progress.dart';
import 'ledger_signing_exchange.dart';
import 'ledger_signing_status_gate.dart';

export 'ledger_signing_status_gate.dart';
export 'ledger_signing_exchange.dart' show LedgerIronwoodDataRejected;

typedef LedgerPcztSigner =
    Future<List<int>> Function(String accountUuid, List<int> pcztBytes);
typedef LedgerVotingPcztSigner =
    Future<List<LedgerVotingSignature>> Function(
      String accountUuid,
      List<int> pcztBytes,
    );
typedef LedgerOperationCanceller = Future<void> Function();
typedef LedgerWalletDbPathLoader = Future<String> Function();
final ledgerWalletDbPathProvider = Provider<LedgerWalletDbPathLoader>((_) {
  return getWalletDbPath;
});

final ledgerRustOperationCancellerProvider = Provider<LedgerOperationCanceller>(
  (_) => () async {
    rust_ledger.ledgerCancelOperation();
  },
);

class LedgerVotingSignature {
  const LedgerVotingSignature({
    required this.pool,
    required this.actionIndex,
    required this.signature,
  });

  final int pool;
  final int actionIndex;
  final List<int> signature;
}

LedgerVotingSignature requireMatchingLedgerVotingSignature({
  required List<LedgerVotingSignature> signatures,
  required int actionIndex,
}) {
  if (signatures.length != 1) {
    throw StateError(
      'Ledger returned a different number of voting signatures than requested.',
    );
  }
  final signature = signatures.single;
  if (signature.pool != 1 ||
      signature.actionIndex != actionIndex ||
      signature.signature.length != 64) {
    throw StateError(
      'Ledger returned a voting signature that does not match this bundle.',
    );
  }
  return signature;
}

final ledgerOperationCancellerProvider = Provider<LedgerOperationCanceller>((
  ref,
) {
  final requests = ref.watch(ledgerDeviceRequestsProvider);
  return () => requests.cancelWhile(() async {
    ref.read(ledgerSigningProgressProvider.notifier).cancel();
    ref.read(ledgerMobileSigningStatusGateProvider).cancelPending();
    try {
      await ref.read(ledgerRustOperationCancellerProvider)();
    } finally {
      try {
        await ref.read(ledgerMobileBleServiceProvider).cancelSigning();
      } catch (_) {
        // Cancelling an idle transport is best-effort and must not hide the
        // active transport's result, including a Rust cancellation failure.
      }
    }
  });
});

/// Only valid inside a transport callback: [LedgerConnectionService] runs app
/// readiness before invoking one, which is what publishes the version.
String? _readyAppVersion(Ref ref) =>
    ref.read(ledgerAppReadinessStateProvider).version;

/// Full PCZT signing. Rust refuses what the connected app cannot sign before
/// sending it, from the version readiness reads.
final ledgerPcztSignerProvider = Provider<LedgerPcztSigner>((ref) {
  final capability = ref.watch(ledgerStaticCapabilityProvider);
  final loadWalletDbPath = ref.watch(ledgerWalletDbPathProvider);
  final networkName = ref.watch(
    rpcEndpointProvider.select((endpoint) => endpoint.networkName),
  );
  return (accountUuid, pcztBytes) async {
    final check = ref.read(ledgerDeviceRequestsProvider).capture();
    ref
        .read(ledgerAppReadinessStateProvider.notifier)
        .update(const LedgerAppReadinessState.idle());
    final progress = ref
        .read(ledgerSigningProgressProvider.notifier)
        .begin(accountUuid);
    capability.requireSupported();
    final dbPath = await loadWalletDbPath();
    check();
    return ref
        .read(ledgerConnectionServiceProvider)
        .run(
          accountUuid: accountUuid,
          onBluetoothConnected: (device) =>
              progress('preparing', deviceModel: device.model),
          usb: () async => (await _signUsbWithProgress(
            progress: progress,
            compact: false,
            dbPath: dbPath,
            accountUuid: accountUuid,
            pcztBytes: pcztBytes,
            network: networkName,
            appVersion: _readyAppVersion(ref),
          )).signedPczt!,
          bluetooth: (mobile) async {
            return ref.read(ledgerMobileSigningStatusGateProvider).run(
              () async {
                check();
                final plan = await rust_ledger
                    .ledgerBuildPcztFullSigningApduPlan(
                      dbPath: dbPath,
                      accountUuid: accountUuid,
                      pcztBytes: pcztBytes,
                      network: networkName,
                      appSupport: ledgerAppSupport(_readyAppVersion(ref)),
                    );
                check();
                final responses = await exchangeLedgerSigningPlan(
                  mobile: mobile,
                  plan: plan,
                  check: check,
                  progress: progress,
                  appVersion: _readyAppVersion(ref),
                );
                check();
                return rust_ledger.ledgerFinalizeMobilePcztFullSigning(
                  dbPath: dbPath,
                  accountUuid: accountUuid,
                  pcztBytes: pcztBytes,
                  network: networkName,
                  responses: responses,
                );
              },
            );
          },
        );
  };
});

/// Compact signing boundary for flows that persist the proofed PCZT separately
/// and only need Ledger's spend-authorization signatures.
final ledgerActionPcztSignerProvider = Provider<LedgerVotingPcztSigner>(
  (ref) => _compactLedgerSigner(ref, voting: false),
);

LedgerVotingPcztSigner _compactLedgerSigner(Ref ref, {required bool voting}) {
  final capability = ref.watch(ledgerStaticCapabilityProvider);
  final loadWalletDbPath = ref.watch(ledgerWalletDbPathProvider);
  final networkName = ref.watch(
    rpcEndpointProvider.select((endpoint) => endpoint.networkName),
  );
  return (accountUuid, pcztBytes) async {
    final check = ref.read(ledgerDeviceRequestsProvider).capture();
    ref
        .read(ledgerAppReadinessStateProvider.notifier)
        .update(const LedgerAppReadinessState.idle());
    final progress = ref
        .read(ledgerSigningProgressProvider.notifier)
        .begin(accountUuid);
    capability.requireSupported();
    final dbPath = await loadWalletDbPath();
    check();
    final signatures = await ref
        .read(ledgerConnectionServiceProvider)
        .run(
          accountUuid: accountUuid,
          onBluetoothConnected: (device) =>
              progress('preparing', deviceModel: device.model),
          usb: () async => (await _signUsbWithProgress(
            progress: progress,
            compact: true,
            voting: voting,
            dbPath: dbPath,
            accountUuid: accountUuid,
            pcztBytes: pcztBytes,
            network: networkName,
            appVersion: _readyAppVersion(ref),
          )).signatures,
          bluetooth: (mobile) => ref
              .read(ledgerMobileSigningStatusGateProvider)
              .run(
                () => _signMobileVotingPczt(
                  voting: voting,
                  check: check,
                  progress: progress,
                  mobile: mobile,
                  dbPath: dbPath,
                  accountUuid: accountUuid,
                  pcztBytes: pcztBytes,
                  networkName: networkName,
                  appSupport: ledgerAppSupport(_readyAppVersion(ref)),
                  appVersion: _readyAppVersion(ref),
                ),
              ),
        );
    return [
      for (final signature in signatures)
        LedgerVotingSignature(
          pool: signature.pool,
          actionIndex: signature.actionIndex,
          signature: signature.sig,
        ),
    ];
  };
}

/// Voting deliberately consumes only action signatures, not a transaction-like
/// signed PCZT. The host memo associated with the request is not asserted to be
/// clear-sign metadata displayed by the current Ledger Zcash app.
final ledgerVotingPcztSignerProvider = Provider<LedgerVotingPcztSigner>((ref) {
  return _compactLedgerSigner(ref, voting: true);
});

Future<List<rust_ledger.LedgerActionSig>> _signMobileVotingPczt({
  required bool voting,
  required void Function() check,
  required void Function(String) progress,
  required LedgerMobileBleService mobile,
  required String dbPath,
  required String accountUuid,
  required List<int> pcztBytes,
  required String networkName,
  required LedgerAppSupport appSupport,
  required String? appVersion,
}) async {
  check();
  final plan = await rust_ledger.ledgerBuildPcztSigningApduPlan(
    dbPath: dbPath,
    accountUuid: accountUuid,
    pcztBytes: pcztBytes,
    network: networkName,
    appSupport: appSupport,
  );
  check();
  final responses = await exchangeLedgerSigningPlan(
    mobile: mobile,
    plan: plan,
    check: check,
    progress: progress,
    appVersion: appVersion,
  );
  check();
  if (voting && ledgerRejectedIronwoodData(plan.commands, responses)) {
    throw const LedgerIronwoodDataRejected(
      'ledger_status_6a80: Ledger rejected Ironwood transaction data',
    );
  }
  return rust_ledger.ledgerFinalizeMobilePcztSigning(
    dbPath: dbPath,
    accountUuid: accountUuid,
    pcztBytes: pcztBytes,
    network: networkName,
    responses: responses,
  );
}

Future<rust_ledger.LedgerSigningEvent> _signUsbWithProgress({
  required String dbPath,
  required String accountUuid,
  required List<int> pcztBytes,
  required String network,
  required bool compact,
  bool voting = false,
  required String? appVersion,
  required LedgerSigningProgressReporter progress,
}) async {
  rust_ledger.LedgerSigningEvent? result;
  var rejectedIronwoodData = false;
  var reviewing = false;
  await for (final event in rust_ledger.ledgerSignWithProgress(
    dbPath: dbPath,
    accountUuid: accountUuid,
    pcztBytes: pcztBytes,
    network: network,
    compact: compact,
    appSupport: ledgerAppSupport(appVersion),
    // USB signing opens a new session; Rust holds it to this version.
    appVersion: appVersion,
  )) {
    if (event.phase == 'ironwoodDataRejected') {
      rejectedIronwoodData = true;
      continue;
    }
    if (event.error case final error?) {
      if (voting && rejectedIronwoodData) {
        throw LedgerIronwoodDataRejected(error);
      }
      throw ledgerSigningError(
        StateError(error),
        appVersion: appVersion,
        reviewing: reviewing,
      );
    }
    if (event.phase == 'complete') {
      result = event;
    } else {
      reviewing = event.phase == 'reviewing';
      progress(event.phase, deviceModel: event.deviceModel);
    }
  }
  if (result == null) {
    throw StateError('Ledger signing ended without a result.');
  }
  return result;
}
