import 'dart:async' show Completer;
import 'dart:io' show Platform;
import 'dart:typed_data' show Uint8List;

import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter/services.dart' show MethodChannel, PlatformException;

import '../../../core/config/rpc_endpoint_config.dart';
import '../../../core/layout/app_form_factor.dart';
import '../../../core/storage/app_secure_store.dart';
import '../../../core/storage/linux_keyring_coordinator.dart';
import '../../../core/storage/wallet_paths.dart';
import '../../../providers/account_provider.dart';
import '../../../providers/app_security_provider.dart';
import '../../../providers/rpc_endpoint_failover_provider.dart';
import '../../../rust/api/sync.dart' as rust_sync;
import '../../../rust/api/vault_send.dart' as rust_vault;
import '../../../rust/wallet/vault/qr_transport.dart'
    show VaultRequestQrProfile;
import '../../ledger/services/ledger_immediate_migration_service.dart'
    show waitForHardwareMigrationProofs;
import '../models/ironwood_migration_phases.dart';
import 'ironwood_migration_background_credential_store.dart';
import 'ironwood_migration_operation_registry.dart';

const _credentialRecoveryRequiredError =
    'Ironwood migration credential is missing for the active run.'; // l10n-ignore: matched or logged error text

bool ironwoodMigrationNeedsCredentialRecovery(String? error) {
  return error?.contains(_credentialRecoveryRequiredError) ?? false;
}

/// Platform error code the native outbox reports when a batch record exists
/// under the requested batch id but cannot deliver that run's scheduled
/// transactions — no items, or items that do not cover them.
///
/// This is the state a recovery exists to repair, so inspection calls treat it
/// as "no usable batch" rather than a failure. Staging can merge the missing
/// items back into that record; refusing early leaves the run stuck with
/// nothing able to restore it.
const kIronwoodMigrationConflictingOutboxBatchCode =
    'ironwood_outbox_conflicting_batch';

bool _isConflictingOutboxBatchError(Object error) =>
    error is PlatformException &&
    error.code == kIronwoodMigrationConflictingOutboxBatchCode;

/// Whether a conflicting native batch for this run may be discarded and rebuilt
/// without losing delivery state.
///
/// Only before anything of the run reaches the network. After that the record
/// can hold submission or receipt state that a rebuild would drop, so such a
/// conflict must surface instead of being cleared automatically.
bool _canDiscardStaleNativeOutboxBatch(rust_sync.MigrationStatus status) {
  if (status.broadcastedTxCount > 0 || status.confirmedTxCount > 0) {
    return false;
  }
  return status.scheduledBroadcasts.every(
    (broadcast) => broadcast.status.toLowerCase() == 'scheduled',
  );
}

/// A malformed reply from the native migration outbox channel.
///
/// This is a transport fault, not a credential fault. Recovery paths must not
/// read it as an unusable credential: a channel or payload-shape mismatch would
/// otherwise be reported to the user as "the stored migration credential cannot
/// restore the scheduled transaction" and could route an explicit recovery into
/// run retirement. It stays a [FormatException] subtype so callers that already
/// treat malformed stored payloads as recoverable keep working.
class IronwoodMigrationOutboxProtocolException extends FormatException {
  const IronwoodMigrationOutboxProtocolException(super.message);
}

/// The stored credential manifest belongs to a different wallet context
/// (network, account, or database) than the active one.
class IronwoodMigrationCredentialContextMismatchException extends StateError {
  IronwoodMigrationCredentialContextMismatchException()
    : super(
        'Ironwood migration credential manifest does not match the active ' // l10n-ignore: matched or logged error text
        'wallet context.',
      );
}

/// Whether [error] means the stored background credential can no longer unlock
/// this run's persisted transactions, which is the only condition that may
/// escalate to credential recovery.
///
/// Native-channel protocol faults are excluded on purpose. The remaining text
/// match covers the one signal that has no typed channel yet: Rust reports a
/// failed payload decrypt as a plain string across FRB
/// (`rust/src/wallet/secret_payload.rs`). Do not extend this list without a
/// captured runtime error to justify the entry.
bool _isUnusableMigrationCredentialError(Object error) {
  if (error is IronwoodMigrationOutboxProtocolException) return false;
  if (error is FormatException ||
      error is IronwoodMigrationBackgroundCredentialRunMismatchException ||
      error is IronwoodMigrationCredentialContextMismatchException) {
    return true;
  }
  const undecryptable =
      'Failed to decrypt secure-storage payload'; // l10n-ignore: storage error text
  return error.toString().contains(undecryptable);
}

typedef IronwoodMigrationStatusGetter =
    Future<rust_sync.MigrationStatus> Function({
      required String dbPath,
      required String network,
      required String accountUuid,
    });

typedef IronwoodMigrationStatusesGetter =
    Future<List<rust_sync.MigrationStatusEntry>> Function({
      required String dbPath,
      required String network,
      required List<String> accountUuids,
    });

typedef IronwoodMigrationPrivatePlanGetter =
    Future<rust_sync.OrchardMigrationPrivatePlan?> Function({
      required String dbPath,
      required String network,
      required String accountUuid,
    });

typedef IronwoodMigrationImmediatePlanGetter =
    Future<rust_sync.OrchardMigrationImmediatePlan?> Function({
      required String dbPath,
      required String network,
      required String accountUuid,
    });

typedef IronwoodMigrationWalletDbPathGetter = Future<String> Function();
typedef IronwoodMigrationEndpointGetter = RpcEndpointConfig Function();
typedef IronwoodMigrationPasswordGetter = String Function();
typedef IronwoodMigrationMnemonicBytesGetter =
    Future<List<int>?> Function(String accountUuid);
typedef IronwoodMigrationPlatformCheck = bool Function();
typedef IronwoodMigrationBackgroundScheduler = Future<bool> Function();
typedef IronwoodMigrationBackgroundCanceler = Future<void> Function();
typedef IronwoodMigrationBackgroundQuiescer = Future<void> Function();
typedef IronwoodMigrationBackgroundResumer = Future<void> Function();
typedef IronwoodMigrationPreparationRuntimeStateGetter =
    Future<IronwoodMigrationPreparationRuntimeState> Function({
      required String network,
      required String accountUuid,
      required String runId,
    });

/// Whether this device has a background denomination-preparation lane at all.
///
/// Deliberately separate from [IronwoodMigrationPreparationRuntimeState]: that
/// enum answers "what is this run's tracking task doing right now", which is
/// per-scope and changes constantly, while this answers "can such a task exist
/// on this OS build", which is device-static and scope-independent. Copy has to
/// read the second one before it may promise anything about closing the app.
typedef IronwoodMigrationPreparationTrackingSupportCheck =
    Future<bool> Function();
typedef IronwoodMigrationPreparationForegroundContinuationAcknowledger =
    Future<void> Function({
      required String network,
      required String accountUuid,
      required String runId,
    });
typedef IronwoodMigrationAccountRevoker =
    Future<void> Function({
      required String network,
      required String accountUuid,
    });
typedef IronwoodMigrationOutboxBatchDiscarder =
    Future<bool> Function({required String batchId});
typedef IronwoodMigrationNotificationAuthorizationRequester =
    Future<bool> Function();
typedef IronwoodMigrationNotificationAuthorizationStatusGetter =
    Future<IronwoodMigrationNotificationAuthorizationStatus> Function();
typedef IronwoodMigrationNotificationSettingsOpener = Future<bool> Function();
typedef IronwoodMigrationHardwareAccountCheck =
    bool Function(String accountUuid);

enum IronwoodMigrationNotificationAuthorizationStatus {
  notDetermined,
  denied,
  authorized;

  static IronwoodMigrationNotificationAuthorizationStatus fromNative(
    Object? value,
  ) {
    return switch (value) {
      'notDetermined' => notDetermined,
      'denied' => denied,
      'authorized' => authorized,
      _ => denied,
    };
  }

  bool get allowsBackgroundMigration => this == authorized;
}

enum IronwoodMigrationPreparationRuntimeState {
  idle,
  disabled,
  scheduled,
  running,
  handoffRequested,
  foregroundContinuationPending;

  static IronwoodMigrationPreparationRuntimeState fromNative(Object? value) {
    return switch (value) {
      'disabled' => disabled,
      'scheduled' => scheduled,
      'running' => running,
      'handoffRequested' => handoffRequested,
      'foregroundContinuationPending' => foregroundContinuationPending,
      _ => idle,
    };
  }

  bool get hasAutomaticBackgroundWork =>
      this == scheduled || this == running || this == handoffRequested;
}

typedef IronwoodMigrationSoftwareStarter =
    Future<rust_sync.IronwoodMigrationResult> Function({
      required String dbPath,
      required String lightwalletdUrl,
      required String network,
      required String accountUuid,
      required List<int> mnemonicBytes,
      required String password,
      required String saltBase64,
      required List<rust_sync.MigrationScheduledTransfer> approvedSchedule,
    });
typedef IronwoodMigrationImmediateStarter =
    Future<rust_sync.IronwoodMigrationResult> Function({
      required String dbPath,
      required String lightwalletdUrl,
      required String network,
      required String accountUuid,
      required List<int> mnemonicBytes,
      required BigInt approvedTotalInputZatoshi,
      required BigInt approvedFeeZatoshi,
      required BigInt approvedMigratedZatoshi,
      required int approvedInputNoteCount,
    });
typedef IronwoodMigrationUnbroadcastRetirer =
    Future<void> Function({
      required String dbPath,
      required String lightwalletdUrl,
      required String network,
      required String accountUuid,
      required String expectedRunId,
    });
typedef IronwoodMigrationStopper =
    Future<void> Function({
      required String dbPath,
      required String lightwalletdUrl,
      required String network,
      required String accountUuid,
      required String expectedRunId,
      required List<String> nativeAttemptedTxids,
    });
typedef IronwoodMigrationMacosSoftwareStarter =
    Future<rust_sync.IronwoodMigrationResult> Function({
      required String dbPath,
      required String lightwalletdUrl,
      required String network,
      required String accountUuid,
      required String password,
      required String saltBase64,
      required List<rust_sync.MigrationScheduledTransfer> approvedSchedule,
    });
typedef IronwoodMigrationDueBroadcaster =
    Future<rust_sync.IronwoodMigrationResult> Function({
      required String dbPath,
      required String lightwalletdUrl,
      required String network,
      required String accountUuid,
      required String password,
      required String saltBase64,
      int? walletOpenTipHeight,
    });
typedef IronwoodMigrationOutboxPreparer =
    Future<rust_sync.IronwoodMigrationResult> Function({
      required String dbPath,
      required String lightwalletdUrl,
      required String network,
      required String accountUuid,
      required String password,
      required String saltBase64,
    });
typedef IronwoodMigrationOutboxExporter =
    Future<rust_sync.MigrationOutboxBatch?> Function({
      required String dbPath,
      required String network,
      required String accountUuid,
      required String password,
      required String saltBase64,
    });
typedef IronwoodMigrationOutboxReceiptReconciler =
    Future<void> Function({
      required String dbPath,
      required String network,
      required String accountUuid,
      required String runId,
      required String txidHex,
      required String outcome,
      required int remoteHeight,
      String? responseMessage,
      required List<rust_sync.MigrationOutboxScheduleUpdate> scheduleUpdates,
      Uint8List? acceptedRawTransaction,
    });
typedef IronwoodMigrationOutboxBatchStager =
    Future<Map<String, String>> Function(Map<String, Object?> payload);
typedef IronwoodMigrationOutboxBatchArmer =
    Future<bool> Function({
      required String batchId,
      required Map<String, String> expectedDigests,
    });
typedef IronwoodMigrationOutboxBatchRecoverer =
    Future<bool> Function({
      required String batchId,
      required String network,
      required String accountUuid,
      required String runId,
      required String lightwalletdUrl,
      required List<String> expectedTxids,
    });
typedef IronwoodMigrationOutboxBatchChecker =
    Future<bool> Function({
      required String batchId,
      required String network,
      required String accountUuid,
      required String runId,
      required List<String> expectedTxids,
      required List<String> requiredTxids,
    });
typedef IronwoodMigrationOutboxReceiptLister =
    Future<List<Map<Object?, Object?>>> Function();
typedef IronwoodMigrationOutboxAttemptedTxidLister =
    Future<List<String>> Function({
      required String network,
      required String accountUuid,
      required String runId,
    });
typedef IronwoodMigrationOutboxReceiptAcknowledger =
    Future<void> Function(List<String> receiptIds);
typedef IronwoodMigrationOutboxForegroundRunner =
    Future<IronwoodMigrationOutboxRunResult> Function();
typedef IronwoodMigrationVerifiedProofReadinessRecorder =
    Future<bool> Function({
      required String network,
      required String accountUuid,
      required String runId,
      required int observedHeight,
    });
typedef IronwoodMigrationDueOutboxRecoveryRunner =
    Future<IronwoodMigrationOutboxRunResult> Function({
      required String network,
      required String accountUuid,
    });

enum IronwoodMigrationOutboxRunOutcome {
  noWork,
  waiting,
  accepted,
  needsUserAction,
  temporarilyUnavailable,
  cancelled,
}

class IronwoodMigrationOutboxRunResult {
  const IronwoodMigrationOutboxRunResult({
    required this.outcome,
    this.nextHeight,
    this.observedHeight,
    this.accountUuid,
    this.retryDelay,
    this.heldForUpgradeTxids = const {},
  });

  factory IronwoodMigrationOutboxRunResult.fromMap(
    Map<Object?, Object?> values,
  ) {
    final outcome = switch (values['outcome']) {
      'noWork' => IronwoodMigrationOutboxRunOutcome.noWork,
      'waiting' => IronwoodMigrationOutboxRunOutcome.waiting,
      'accepted' => IronwoodMigrationOutboxRunOutcome.accepted,
      'needsUserAction' => IronwoodMigrationOutboxRunOutcome.needsUserAction,
      'temporarilyUnavailable' =>
        IronwoodMigrationOutboxRunOutcome.temporarilyUnavailable,
      'cancelled' => IronwoodMigrationOutboxRunOutcome.cancelled,
      _ => throw const IronwoodMigrationOutboxProtocolException(
        'Ironwood migration outbox returned an invalid outcome.',
      ),
    };
    return IronwoodMigrationOutboxRunResult(
      outcome: outcome,
      nextHeight: (values['nextHeight'] as num?)?.toInt(),
      observedHeight: (values['observedHeight'] as num?)?.toInt(),
      accountUuid: values['accountUuid'] as String?,
      heldForUpgradeTxids: {
        for (final txid
            in (values['heldForUpgradeTxids'] as List<Object?>?) ?? const [])
          if (txid is String) txid.toLowerCase(),
      },
      retryDelay: switch (values['delaySeconds']) {
        final num seconds when seconds > 0 => Duration(
          milliseconds: (seconds * Duration.millisecondsPerSecond).ceil(),
        ),
        _ => null,
      },
    );
  }

  final IronwoodMigrationOutboxRunOutcome outcome;
  final int? nextHeight;
  final int? observedHeight;
  final String? accountUuid;
  final Duration? retryDelay;

  /// Due parts that wait for the network upgrade rather than a retry.
  final Set<String> heldForUpgradeTxids;
}

typedef IronwoodMigrationKeystoneDenominationPreparer =
    Future<rust_sync.KeystoneMigrationSigningRequest> Function({
      required String dbPath,
      required String network,
      required String accountUuid,
      required List<rust_sync.MigrationScheduledTransfer> approvedSchedule,
    });
typedef IronwoodMigrationKeystoneSingleQrPreparer =
    Future<rust_sync.KeystoneMigrationSigningRequest> Function({
      required String dbPath,
      required String network,
      required String accountUuid,
      required List<rust_sync.MigrationScheduledTransfer> approvedSchedule,
    });
typedef IronwoodMigrationKeystoneImmediatePreparer =
    Future<rust_sync.KeystoneMigrationSigningRequest> Function({
      required String dbPath,
      required String network,
      required String accountUuid,
      required BigInt approvedTotalInputZatoshi,
      required BigInt approvedFeeZatoshi,
      required BigInt approvedMigratedZatoshi,
      required int approvedInputNoteCount,
      required bool keystoneBatch,
    });
typedef IronwoodMigrationKeystoneImmediateCompleter =
    Future<rust_sync.IronwoodMigrationResult> Function({
      required String dbPath,
      required String lightwalletdUrl,
      required String network,
      required String accountUuid,
      required String requestId,
      required List<rust_sync.KeystoneSignedMigrationMessage> signedMessages,
    });
typedef IronwoodMigrationPrivateDraftCreator =
    Future<String> Function({
      required String dbPath,
      required String network,
      required String accountUuid,
      required List<rust_sync.MigrationScheduledTransfer> approvedSchedule,
    });
typedef IronwoodMigrationKeystoneDenominationCompleter =
    Future<rust_sync.IronwoodMigrationResult> Function({
      required String dbPath,
      required String lightwalletdUrl,
      required String network,
      required String accountUuid,
      required String requestId,
      required List<rust_sync.KeystoneSignedMigrationMessage> signedMessages,
      required String password,
      required String saltBase64,
      required List<rust_sync.MigrationScheduledTransfer> approvedSchedule,
    });
typedef IronwoodMigrationKeystoneSingleQrCompleter =
    Future<rust_sync.IronwoodMigrationResult> Function({
      required String dbPath,
      required String lightwalletdUrl,
      required String network,
      required String accountUuid,
      required String requestId,
      required List<rust_sync.KeystoneSignedMigrationMessage> signedMessages,
      required String password,
      required String saltBase64,
    });
typedef IronwoodMigrationKeystoneBatchPreparer =
    Future<rust_sync.KeystoneMigrationSigningRequest> Function({
      required String dbPath,
      required String network,
      required String accountUuid,
    });
typedef IronwoodMigrationKeystoneBatchCompleter =
    Future<rust_sync.IronwoodMigrationResult> Function({
      required String dbPath,
      required String network,
      required String accountUuid,
      required String requestId,
      required List<rust_sync.KeystoneSignedMigrationMessage> signedMessages,
      required String password,
      required String saltBase64,
    });
typedef IronwoodMigrationKeystoneProofStatusGetter =
    Future<rust_sync.KeystoneMigrationProofStatus> Function({
      required String requestId,
    });
typedef IronwoodMigrationKeystoneRequestDiscarder =
    Future<void> Function({required String requestId});

Future<rust_sync.KeystoneMigrationSigningRequest>
_defaultPrepareKeystoneDenominationMigration({
  required String dbPath,
  required String network,
  required String accountUuid,
  required List<rust_sync.MigrationScheduledTransfer> approvedSchedule,
}) => rust_sync.prepareOrchardMigrationDenominationsPczt(
  dbPath: dbPath,
  network: network,
  accountUuid: accountUuid,
  approvedSchedule: approvedSchedule,
  spacePreparationBroadcasts: kAppFormFactor == AppFormFactor.desktop,
);

Future<rust_sync.KeystoneMigrationSigningRequest>
_defaultPrepareKeystoneSingleQrMigration({
  required String dbPath,
  required String network,
  required String accountUuid,
  required List<rust_sync.MigrationScheduledTransfer> approvedSchedule,
}) => rust_sync.prepareOrchardMigrationSingleQrPczt(
  dbPath: dbPath,
  network: network,
  accountUuid: accountUuid,
  approvedSchedule: approvedSchedule,
  spacePreparationBroadcasts: kAppFormFactor == AppFormFactor.desktop,
);

Future<rust_sync.IronwoodMigrationResult> _defaultStartSoftwareMigration({
  required String dbPath,
  required String lightwalletdUrl,
  required String network,
  required String accountUuid,
  required List<int> mnemonicBytes,
  required String password,
  required String saltBase64,
  required List<rust_sync.MigrationScheduledTransfer> approvedSchedule,
}) => rust_sync.migrateOrchardToIronwood(
  dbPath: dbPath,
  lightwalletdUrl: lightwalletdUrl,
  network: network,
  accountUuid: accountUuid,
  mnemonicBytes: mnemonicBytes,
  password: password,
  saltBase64: saltBase64,
  approvedSchedule: approvedSchedule,
  spacePreparationBroadcasts: kAppFormFactor == AppFormFactor.desktop,
);

Future<rust_sync.IronwoodMigrationResult> _defaultStartMacosSoftwareMigration({
  required String dbPath,
  required String lightwalletdUrl,
  required String network,
  required String accountUuid,
  required String password,
  required String saltBase64,
  required List<rust_sync.MigrationScheduledTransfer> approvedSchedule,
}) => rust_sync.migrateOrchardToIronwoodWithMacosStoredMnemonic(
  dbPath: dbPath,
  lightwalletdUrl: lightwalletdUrl,
  network: network,
  accountUuid: accountUuid,
  password: password,
  saltBase64: saltBase64,
  approvedSchedule: approvedSchedule,
  spacePreparationBroadcasts: kAppFormFactor == AppFormFactor.desktop,
);

Future<rust_sync.IronwoodMigrationResult>
_defaultCompleteKeystoneDenominationMigration({
  required String dbPath,
  required String lightwalletdUrl,
  required String network,
  required String accountUuid,
  required String requestId,
  required List<rust_sync.KeystoneSignedMigrationMessage> signedMessages,
  required String password,
  required String saltBase64,
  required List<rust_sync.MigrationScheduledTransfer> approvedSchedule,
}) => rust_sync.completeOrchardMigrationDenominationsPczt(
  dbPath: dbPath,
  lightwalletdUrl: lightwalletdUrl,
  network: network,
  accountUuid: accountUuid,
  requestId: requestId,
  signedMessages: signedMessages,
  password: password,
  saltBase64: saltBase64,
  approvedSchedule: approvedSchedule,
);

Future<rust_sync.IronwoodMigrationResult>
_defaultCompleteKeystoneSingleQrMigration({
  required String dbPath,
  required String lightwalletdUrl,
  required String network,
  required String accountUuid,
  required String requestId,
  required List<rust_sync.KeystoneSignedMigrationMessage> signedMessages,
  required String password,
  required String saltBase64,
}) => rust_sync.completeOrchardMigrationSingleQrPczt(
  dbPath: dbPath,
  lightwalletdUrl: lightwalletdUrl,
  network: network,
  accountUuid: accountUuid,
  requestId: requestId,
  signedMessages: signedMessages,
  password: password,
  saltBase64: saltBase64,
);

Future<String> _defaultCreatePrivateMigrationDraft({
  required String dbPath,
  required String network,
  required String accountUuid,
  required List<rust_sync.MigrationScheduledTransfer> approvedSchedule,
}) => rust_sync.createOrResumePrivateMigrationDraft(
  dbPath: dbPath,
  network: network,
  accountUuid: accountUuid,
  approvedSchedule: approvedSchedule,
  spacePreparationBroadcasts: kAppFormFactor == AppFormFactor.desktop,
);

class IronwoodMigrationService {
  IronwoodMigrationService({
    required this.getWalletDbPath,
    required this.getStatus,
    IronwoodMigrationStatusesGetter? getStatuses,
    required this.getPrivatePlan,
    required this.secureStore,
    LinuxKeyringCoordinator? keyringCoordinator,
    bool Function()? isRequestCurrent,
    IronwoodMigrationBackgroundCredentialStore? backgroundCredentialStore,
    IronwoodMigrationEndpointGetter? getEndpoint,
    this.resolveEndpoint,
    IronwoodMigrationPasswordGetter? getSessionPassword,
    IronwoodMigrationMnemonicBytesGetter? getMnemonicBytesForAccount,
    IronwoodMigrationPlatformCheck? isMacOS,
    IronwoodMigrationPlatformCheck? isMobile,
    IronwoodMigrationPlatformCheck? isIOS,
    IronwoodMigrationPlatformCheck? isAndroid,
    IronwoodMigrationPlatformCheck? supportsBackgroundMigration,
    IronwoodMigrationHardwareAccountCheck? isHardwareAccount,
    IronwoodMigrationBackgroundScheduler? scheduleBackgroundMigration,
    IronwoodMigrationBackgroundScheduler? startBackgroundPreparation,
    IronwoodMigrationBackgroundCanceler? cancelBackgroundMigration,
    IronwoodMigrationBackgroundQuiescer? quiesceBackgroundMigration,
    IronwoodMigrationBackgroundResumer? resumeBackgroundMigration,
    IronwoodMigrationPreparationRuntimeStateGetter? getPreparationRuntimeState,
    IronwoodMigrationPreparationTrackingSupportCheck?
    supportsBackgroundPreparationTracking,
    IronwoodMigrationPreparationForegroundContinuationAcknowledger?
    acknowledgePreparationForegroundContinuation,
    IronwoodMigrationAccountRevoker? revokeMigrationAccount,
    IronwoodMigrationOutboxBatchDiscarder? discardMigrationOutboxBatch,
    IronwoodMigrationNotificationAuthorizationRequester?
    requestNotificationAuthorization,
    IronwoodMigrationNotificationAuthorizationStatusGetter?
    getNotificationAuthorizationStatus,
    IronwoodMigrationNotificationSettingsOpener? openNotificationSettings,
    IronwoodMigrationSoftwareStarter? startSoftwareMigration,
    IronwoodMigrationImmediatePlanGetter? getImmediatePlan,
    IronwoodMigrationImmediateStarter? startImmediateMigration,
    IronwoodMigrationUnbroadcastRetirer? retireUnbroadcastMigration,
    IronwoodMigrationStopper? stopMigrationRun,
    IronwoodMigrationMacosSoftwareStarter? startMacosSoftwareMigration,
    IronwoodMigrationDueBroadcaster? broadcastDueMigration,
    IronwoodMigrationOutboxPreparer? prepareMigrationOutbox,
    IronwoodMigrationOutboxExporter? exportMigrationOutbox,
    IronwoodMigrationOutboxReceiptReconciler? reconcileMigrationOutboxReceipt,
    IronwoodMigrationOutboxBatchStager? stageMigrationOutboxBatch,
    IronwoodMigrationOutboxBatchArmer? armMigrationOutboxBatch,
    IronwoodMigrationOutboxBatchRecoverer? recoverMigrationOutboxBatch,
    IronwoodMigrationOutboxBatchChecker? hasMigrationOutboxBatch,
    IronwoodMigrationOutboxReceiptLister? listMigrationOutboxReceipts,
    IronwoodMigrationOutboxAttemptedTxidLister?
    listMigrationOutboxAttemptedTxids,
    IronwoodMigrationOutboxReceiptAcknowledger?
    acknowledgeMigrationOutboxReceipts,
    IronwoodMigrationOutboxForegroundRunner? runMigrationOutboxOnceNow,
    IronwoodMigrationVerifiedProofReadinessRecorder?
    recordVerifiedProofReadiness,
    IronwoodMigrationDueOutboxRecoveryRunner? recoverDueMigrationOutbox,
    IronwoodMigrationKeystoneDenominationPreparer?
    prepareKeystoneDenominationMigration,
    IronwoodMigrationKeystoneSingleQrPreparer? prepareKeystoneSingleQrMigration,
    IronwoodMigrationKeystoneImmediatePreparer?
    prepareKeystoneImmediateMigration,
    IronwoodMigrationKeystoneImmediateCompleter?
    completeKeystoneImmediateMigration,
    IronwoodMigrationPrivateDraftCreator? createPrivateMigrationDraft,
    IronwoodMigrationKeystoneDenominationCompleter?
    completeKeystoneDenominationMigration,
    IronwoodMigrationKeystoneSingleQrCompleter?
    completeKeystoneSingleQrMigration,
    IronwoodMigrationKeystoneBatchPreparer? prepareKeystoneBatchMigration,
    IronwoodMigrationKeystoneBatchCompleter? completeKeystoneBatchMigration,
    IronwoodMigrationKeystoneProofStatusGetter? getKeystoneProofStatus,
    IronwoodMigrationKeystoneRequestDiscarder? discardKeystoneMigrationRequest,
    IronwoodMigrationOperationRegistry? operationRegistry,
  }) : keyringCoordinator =
           keyringCoordinator ?? LinuxKeyringCoordinator.instance,
       isRequestCurrent = isRequestCurrent ?? (() => true),
       backgroundCredentialStore =
           backgroundCredentialStore ??
           IronwoodMigrationBackgroundCredentialStore.instance,
       getEndpoint = getEndpoint ?? _missingEndpoint,
       getSessionPassword = getSessionPassword ?? _missingSessionPassword,
       getMnemonicBytesForAccount =
           getMnemonicBytesForAccount ?? _missingMnemonicBytesForAccount,
       getStatuses = getStatuses ?? rust_sync.getOrchardMigrationStatuses,
       isMacOS = isMacOS ?? _defaultIsMacOS,
       isMobile = isMobile ?? _defaultIsMobile,
       isIOS = isIOS ?? _defaultIsIOS,
       isAndroid = isAndroid ?? _defaultIsAndroid,
       supportsBackgroundMigration =
           supportsBackgroundMigration ??
           (scheduleBackgroundMigration == null
               ? _defaultSupportsNativeMigrationOutbox
               : _alwaysTrue),
       isHardwareAccount = isHardwareAccount ?? _defaultIsHardwareAccount,
       scheduleBackgroundMigration =
           scheduleBackgroundMigration ?? _defaultScheduleBackgroundMigration,
       startBackgroundPreparation =
           startBackgroundPreparation ?? _defaultStartBackgroundPreparation,
       cancelBackgroundMigration =
           cancelBackgroundMigration ?? _defaultCancelBackgroundMigration,
       quiesceBackgroundMigration =
           quiesceBackgroundMigration ??
           IronwoodMigrationBackgroundLifecycle.instance.quiesce,
       resumeBackgroundMigration =
           resumeBackgroundMigration ??
           IronwoodMigrationBackgroundLifecycle.instance.resumeAfterMutation,
       getPreparationRuntimeState =
           getPreparationRuntimeState ?? _defaultGetPreparationRuntimeState,
       // Same convention as `supportsBackgroundMigration` above: a caller that
       // supplies its own runtime-state source is not talking to the iOS
       // continued-processing task, so the OS version gate that guards that task
       // does not describe it. Only the default native source is version-gated.
       // The `== null` test reads the constructor parameter, not the field
       // assigned just above — an initializer entry cannot rebind a parameter.
       _supportsBackgroundPreparationTracking =
           supportsBackgroundPreparationTracking ??
           (getPreparationRuntimeState == null
               ? _defaultSupportsBackgroundPreparationTracking
               : _alwaysSupportsPreparationTracking),
       acknowledgePreparationForegroundContinuation =
           acknowledgePreparationForegroundContinuation ??
           _defaultAcknowledgePreparationForegroundContinuation,
       revokeMigrationAccount =
           revokeMigrationAccount ??
           IronwoodMigrationBackgroundLifecycle.instance.revokeAccount,
       discardMigrationOutboxBatch =
           discardMigrationOutboxBatch ?? _defaultDiscardMigrationOutboxBatch,
       _requestNotificationAuthorization =
           requestNotificationAuthorization ??
           _defaultRequestNotificationAuthorization,
       _getNotificationAuthorizationStatus =
           getNotificationAuthorizationStatus ??
           _defaultGetNotificationAuthorizationStatus,
       _openNotificationSettings =
           openNotificationSettings ?? _defaultOpenNotificationSettings,
       startSoftwareMigration =
           startSoftwareMigration ?? _defaultStartSoftwareMigration,
       getImmediatePlan =
           getImmediatePlan ?? rust_sync.getOrchardMigrationImmediatePlan,
       startImmediateMigration =
           startImmediateMigration ??
           rust_sync.migrateOrchardToIronwoodImmediately,
       retireUnbroadcastMigration =
           retireUnbroadcastMigration ??
           rust_sync.retireUnbroadcastOrchardMigration,
       stopMigrationRun = stopMigrationRun ?? rust_sync.abandonOrchardMigration,
       startMacosSoftwareMigration =
           startMacosSoftwareMigration ?? _defaultStartMacosSoftwareMigration,
       broadcastDueMigration =
           broadcastDueMigration ??
           rust_sync.broadcastOneDueOrchardMigrationTransaction,
       prepareMigrationOutbox =
           prepareMigrationOutbox ?? rust_sync.prepareOrchardMigrationOutbox,
       exportMigrationOutbox =
           exportMigrationOutbox ?? rust_sync.exportOrchardMigrationOutbox,
       reconcileMigrationOutboxReceipt =
           reconcileMigrationOutboxReceipt ??
           rust_sync.reconcileOrchardMigrationOutboxReceipt,
       stageMigrationOutboxBatch =
           stageMigrationOutboxBatch ?? _defaultStageMigrationOutboxBatch,
       armMigrationOutboxBatch =
           armMigrationOutboxBatch ?? _defaultArmMigrationOutboxBatch,
       recoverMigrationOutboxBatch =
           recoverMigrationOutboxBatch ?? _defaultRecoverMigrationOutboxBatch,
       hasMigrationOutboxBatch =
           hasMigrationOutboxBatch ?? _defaultHasMigrationOutboxBatch,
       listMigrationOutboxReceipts =
           listMigrationOutboxReceipts ?? _defaultListMigrationOutboxReceipts,
       listMigrationOutboxAttemptedTxids =
           listMigrationOutboxAttemptedTxids ??
           _defaultListMigrationOutboxAttemptedTxids,
       acknowledgeMigrationOutboxReceipts =
           acknowledgeMigrationOutboxReceipts ??
           _defaultAcknowledgeMigrationOutboxReceipts,
       runMigrationOutboxOnceNow =
           runMigrationOutboxOnceNow ?? _defaultRunMigrationOutboxOnceNow,
       recordVerifiedProofReadiness =
           recordVerifiedProofReadiness ?? _defaultRecordVerifiedProofReadiness,
       _recoverDueMigrationOutboxOverride = recoverDueMigrationOutbox,
       prepareKeystoneDenominationMigration =
           prepareKeystoneDenominationMigration ??
           _defaultPrepareKeystoneDenominationMigration,
       prepareKeystoneSingleQrMigration =
           prepareKeystoneSingleQrMigration ??
           _defaultPrepareKeystoneSingleQrMigration,
       prepareKeystoneImmediateMigration =
           prepareKeystoneImmediateMigration ??
           rust_sync.prepareOrchardMigrationImmediatePczt,
       completeKeystoneImmediateMigration =
           completeKeystoneImmediateMigration ??
           rust_sync.completeOrchardMigrationImmediatePczt,
       createPrivateMigrationDraft =
           createPrivateMigrationDraft ?? _defaultCreatePrivateMigrationDraft,
       completeKeystoneDenominationMigration =
           completeKeystoneDenominationMigration ??
           _defaultCompleteKeystoneDenominationMigration,
       completeKeystoneSingleQrMigration =
           completeKeystoneSingleQrMigration ??
           _defaultCompleteKeystoneSingleQrMigration,
       prepareKeystoneBatchMigration =
           prepareKeystoneBatchMigration ??
           rust_sync.prepareOrchardMigrationBatchPczt,
       completeKeystoneBatchMigration =
           completeKeystoneBatchMigration ??
           rust_sync.completeOrchardMigrationBatchPczt,
       getKeystoneProofStatus =
           getKeystoneProofStatus ?? rust_sync.keystoneMigrationProofStatus,
       discardKeystoneMigrationRequest =
           discardKeystoneMigrationRequest ??
           rust_sync.discardKeystoneMigrationRequest,
       operationRegistry =
           operationRegistry ?? IronwoodMigrationOperationRegistry.instance;

  final IronwoodMigrationWalletDbPathGetter getWalletDbPath;
  final IronwoodMigrationStatusGetter getStatus;
  final IronwoodMigrationStatusesGetter getStatuses;
  final IronwoodMigrationPrivatePlanGetter getPrivatePlan;
  final IronwoodMigrationImmediatePlanGetter getImmediatePlan;
  final AppSecureStore secureStore;
  final LinuxKeyringCoordinator keyringCoordinator;
  final bool Function() isRequestCurrent;
  final IronwoodMigrationBackgroundCredentialStore backgroundCredentialStore;
  final IronwoodMigrationEndpointGetter getEndpoint;
  final Future<RpcEndpointConfig> Function()? resolveEndpoint;
  final IronwoodMigrationPasswordGetter getSessionPassword;
  final IronwoodMigrationMnemonicBytesGetter getMnemonicBytesForAccount;
  final IronwoodMigrationPlatformCheck isMacOS;
  final IronwoodMigrationPlatformCheck isMobile;
  final IronwoodMigrationPlatformCheck isIOS;
  final IronwoodMigrationPlatformCheck isAndroid;
  final IronwoodMigrationPlatformCheck supportsBackgroundMigration;
  final IronwoodMigrationHardwareAccountCheck isHardwareAccount;
  final IronwoodMigrationBackgroundScheduler scheduleBackgroundMigration;
  final IronwoodMigrationBackgroundScheduler startBackgroundPreparation;
  final IronwoodMigrationBackgroundCanceler cancelBackgroundMigration;
  final IronwoodMigrationBackgroundQuiescer quiesceBackgroundMigration;
  final IronwoodMigrationBackgroundResumer resumeBackgroundMigration;
  final IronwoodMigrationPreparationRuntimeStateGetter
  getPreparationRuntimeState;
  final IronwoodMigrationPreparationTrackingSupportCheck
  _supportsBackgroundPreparationTracking;
  final IronwoodMigrationPreparationForegroundContinuationAcknowledger
  acknowledgePreparationForegroundContinuation;
  final IronwoodMigrationAccountRevoker revokeMigrationAccount;
  final IronwoodMigrationOutboxBatchDiscarder discardMigrationOutboxBatch;
  final IronwoodMigrationNotificationAuthorizationRequester
  _requestNotificationAuthorization;
  final IronwoodMigrationNotificationAuthorizationStatusGetter
  _getNotificationAuthorizationStatus;
  final IronwoodMigrationNotificationSettingsOpener _openNotificationSettings;
  final IronwoodMigrationSoftwareStarter startSoftwareMigration;
  final IronwoodMigrationImmediateStarter startImmediateMigration;
  final IronwoodMigrationUnbroadcastRetirer retireUnbroadcastMigration;
  final IronwoodMigrationStopper stopMigrationRun;
  final IronwoodMigrationMacosSoftwareStarter startMacosSoftwareMigration;
  final IronwoodMigrationDueBroadcaster broadcastDueMigration;
  final IronwoodMigrationOutboxPreparer prepareMigrationOutbox;
  final IronwoodMigrationOutboxExporter exportMigrationOutbox;
  final IronwoodMigrationOutboxReceiptReconciler
  reconcileMigrationOutboxReceipt;
  final IronwoodMigrationOutboxBatchStager stageMigrationOutboxBatch;
  final IronwoodMigrationOutboxBatchArmer armMigrationOutboxBatch;
  final IronwoodMigrationOutboxBatchRecoverer recoverMigrationOutboxBatch;
  final IronwoodMigrationOutboxBatchChecker hasMigrationOutboxBatch;
  final IronwoodMigrationOutboxReceiptLister listMigrationOutboxReceipts;
  final IronwoodMigrationOutboxAttemptedTxidLister
  listMigrationOutboxAttemptedTxids;
  final IronwoodMigrationOutboxReceiptAcknowledger
  acknowledgeMigrationOutboxReceipts;
  final IronwoodMigrationOutboxForegroundRunner runMigrationOutboxOnceNow;
  final IronwoodMigrationVerifiedProofReadinessRecorder
  recordVerifiedProofReadiness;
  final IronwoodMigrationDueOutboxRecoveryRunner?
  _recoverDueMigrationOutboxOverride;
  final IronwoodMigrationKeystoneDenominationPreparer
  prepareKeystoneDenominationMigration;
  final IronwoodMigrationKeystoneSingleQrPreparer
  prepareKeystoneSingleQrMigration;
  final IronwoodMigrationKeystoneImmediatePreparer
  prepareKeystoneImmediateMigration;
  final IronwoodMigrationKeystoneImmediateCompleter
  completeKeystoneImmediateMigration;
  final IronwoodMigrationPrivateDraftCreator createPrivateMigrationDraft;
  final IronwoodMigrationKeystoneDenominationCompleter
  completeKeystoneDenominationMigration;
  final IronwoodMigrationKeystoneSingleQrCompleter
  completeKeystoneSingleQrMigration;
  final IronwoodMigrationKeystoneBatchPreparer prepareKeystoneBatchMigration;
  final IronwoodMigrationKeystoneBatchCompleter completeKeystoneBatchMigration;
  final IronwoodMigrationKeystoneProofStatusGetter getKeystoneProofStatus;
  final IronwoodMigrationKeystoneRequestDiscarder
  discardKeystoneMigrationRequest;
  final IronwoodMigrationOperationRegistry operationRegistry;

  final Map<String, Future<void>> _credentialOperationTails = {};
  final Set<String> _scheduledBackgroundMigrations = {};

  bool get supportsBackgroundMigrationRetry =>
      isMobile() && isIOS() && !isAndroid() && supportsBackgroundMigration();

  bool get _usesNativeMigrationOutbox => isIOS() && !isAndroid();
  bool get _usesNativePreparation => isIOS() && !isAndroid();
  bool get _usesNativeMigrationLifecycle =>
      _usesNativeMigrationOutbox || _usesNativePreparation;

  Future<RpcEndpointConfig> _readyEndpoint() async =>
      resolveEndpoint == null ? getEndpoint() : await resolveEndpoint!();

  /// Reads durable migration state without credential or outbox reconciliation.
  ///
  /// Completion error recovery uses this after a Rust operation may already
  /// have committed. Calling [status] there could repeat the same fallible
  /// post-commit reconciliation that caused the completion to throw.
  Future<rust_sync.MigrationStatus> readOnlyStatus({
    required String network,
    required String accountUuid,
  }) {
    return operationRegistry.run(
      network: network,
      accountUuid: accountUuid,
      operation: () async {
        final dbPath = await getWalletDbPath();
        return getStatus(
          dbPath: dbPath,
          network: network,
          accountUuid: accountUuid,
        );
      },
    );
  }

  Future<IronwoodMigrationNotificationAuthorizationStatus>
  notificationAuthorizationStatus() {
    if (!_usesNativeMigrationOutbox) {
      return Future.value(
        IronwoodMigrationNotificationAuthorizationStatus.denied,
      );
    }
    return _getNotificationAuthorizationStatus();
  }

  Future<IronwoodMigrationNotificationAuthorizationStatus>
  requestNotificationPermission() async {
    if (!_usesNativeMigrationOutbox) {
      return IronwoodMigrationNotificationAuthorizationStatus.denied;
    }
    await _requestNotificationAuthorization();
    return _getNotificationAuthorizationStatus();
  }

  Future<bool> openNotificationSystemSettings() async {
    if (!_usesNativeMigrationOutbox) return false;
    return _openNotificationSettings();
  }

  Future<IronwoodMigrationPreparationRuntimeState> preparationRuntimeState({
    required String accountUuid,
    required String runId,
  }) {
    if (!_usesNativePreparation) {
      return Future.value(IronwoodMigrationPreparationRuntimeState.idle);
    }
    return getPreparationRuntimeState(
      network: getEndpoint().networkName,
      accountUuid: accountUuid,
      runId: runId,
    );
  }

  /// Whether denomination preparation can keep being tracked with Vizor closed.
  ///
  /// [preparationRuntimeState] cannot answer this. On a device without the
  /// background lane the native side has no task to report on, so it answers
  /// `idle` — the same value it reports for a supported device that simply has
  /// nothing armed yet, and the same value this screen's own error paths fall
  /// back to. Copy that promises background progress must consult this instead.
  ///
  /// Fails closed: any platform mismatch or channel error reports unsupported,
  /// because over-promising a background lane strands the run, while
  /// under-promising only asks the user to keep the app open.
  Future<bool> backgroundPreparationTrackingSupported() async {
    if (!_usesNativePreparation) return false;
    try {
      return await _supportsBackgroundPreparationTracking();
    } catch (_) {
      return false;
    }
  }

  Future<void> acknowledgePreparationContinuation({
    required String accountUuid,
    required String runId,
  }) {
    if (!isIOS()) return Future.value();
    return acknowledgePreparationForegroundContinuation(
      network: getEndpoint().networkName,
      accountUuid: accountUuid,
      runId: runId,
    );
  }

  /// Statuses for several accounts, sharing one wallet-summary read.
  ///
  /// `status` computes a full `get_wallet_summary` — across *every*
  /// account — to obtain four pool balances for one. Calling it per
  /// account is quadratic; profiling attributed ~81% of all balance
  /// computations in the process to this sweep. The batched native call
  /// computes that summary once.
  ///
  /// Two deliberate differences from looping over [status]:
  ///
  /// * It does not take the per-account operation-registry queue, so a
  ///   sweep no longer serialises behind unrelated in-flight work. This
  ///   is a read, and callers that need a post-mutation read still use
  ///   the singular [status]. Revoked accounts are reported per entry
  ///   rather than thrown, matching the caller's per-account errors.
  /// * On mobile, [status] does more than read — it resolves credential
  ///   context and drives preparation — so this falls back to the
  ///   per-account path there and batches only on desktop.
  Future<
    ({String? batchDbPath, Map<String, rust_sync.MigrationStatus> statuses})
  >
  statuses({
    required String network,
    required List<String> accountUuids,
    required void Function(String accountUuid, Object error) onAccountError,
  }) async {
    final results = <String, rust_sync.MigrationStatus>{};
    if (accountUuids.isEmpty) return (batchDbPath: null, statuses: results);
    if (isMobile()) {
      for (final accountUuid in accountUuids) {
        try {
          results[accountUuid] = await status(
            network: network,
            accountUuid: accountUuid,
          );
        } catch (error) {
          onAccountError(accountUuid, error);
        }
      }
      return (batchDbPath: null, statuses: results);
    }

    final live = <String>[];
    for (final accountUuid in accountUuids) {
      if (operationRegistry.isRevoked(
        network: network,
        accountUuid: accountUuid,
      )) {
        onAccountError(
          accountUuid,
          IronwoodMigrationAccountRevokedException(accountUuid),
        );
        continue;
      }
      live.add(accountUuid);
    }
    if (live.isEmpty) return (batchDbPath: null, statuses: results);

    final dbPath = await getWalletDbPath();
    final entries = await getStatuses(
      dbPath: dbPath,
      network: network,
      accountUuids: live,
    );

    for (final entry in entries) {
      final entryStatus = entry.status;
      if (entryStatus == null) {
        onAccountError(
          entry.accountUuid,
          StateError(entry.error ?? 'migration status unavailable'),
        );
        continue;
      }
      results[entry.accountUuid] = entryStatus;
    }
    return (batchDbPath: dbPath, statuses: results);
  }

  Future<rust_sync.MigrationStatus> status({
    required String network,
    required String accountUuid,
  }) async {
    return operationRegistry.run(
      network: network,
      accountUuid: accountUuid,
      operation: () async {
        final dbPath = await getWalletDbPath();
        final context = _MigrationCredentialContext(
          dbPath: dbPath,
          network: network,
          accountUuid: accountUuid,
        );
        if (!isMobile()) return _getStatusForContext(context);

        return _serializeCredentialState(context, () async {
          var status = await _getStatusForContext(context);
          if (_usesNativeMigrationOutbox && status.activeRunId != null) {
            final manifest = await backgroundCredentialStore.read(
              network: context.network,
              accountUuid: context.accountUuid,
            );
            if (manifest == null &&
                await _recoverPersistedMigrationOutbox(
                  context: _contextWithCurrentEndpoint(context),
                  status: status,
                )) {
              status = await _getStatusForContext(context);
            }
          }
          await _reconcileBackgroundCredential(
            context: context,
            status: status,
          );
          return status;
        });
      },
    );
  }

  Future<void> stop({
    required String accountUuid,
    required String expectedRunId,
  }) async {
    final endpoint = getEndpoint();
    await operationRegistry.run(
      network: endpoint.networkName,
      accountUuid: accountUuid,
      operation: () async {
        final context = _MigrationCredentialContext(
          dbPath: await getWalletDbPath(),
          network: endpoint.networkName,
          accountUuid: accountUuid,
          lightwalletdUrl: endpoint.normalizedLightwalletdUrl,
        );
        await IronwoodMigrationBackgroundLifecycle.runWithQuiescenceLease(
          'stop:${context.network}:${context.accountUuid}:$expectedRunId',
          () => _serializeCredentialState(context, () async {
            var quiesceAttempted = false;
            var mayResumeBackgroundWork = true;
            try {
              // Native may already have acquired its mutation lease even if the
              // MethodChannel reply is lost, so every attempt gets a matching
              // best-effort resume.
              if (_usesNativeMigrationLifecycle) {
                quiesceAttempted = true;
                await quiesceBackgroundMigration();
              }
              final currentStatus = await _getStatusForContext(context);
              if (currentStatus.activeRunId == null) {
                // This is a cleanup retry after the durable run became
                // terminal. Revoke the stale native batch before retrying
                // idempotent Rust cleanup, so a cleanup error can never resume
                // abandoned work.
                if (_usesNativeMigrationLifecycle) {
                  mayResumeBackgroundWork = false;
                  await revokeMigrationAccount(
                    network: context.network,
                    accountUuid: context.accountUuid,
                  );
                  mayResumeBackgroundWork = true;
                }
                await stopMigrationRun(
                  dbPath: context.dbPath,
                  lightwalletdUrl: endpoint.normalizedLightwalletdUrl,
                  network: context.network,
                  accountUuid: context.accountUuid,
                  expectedRunId: expectedRunId,
                  nativeAttemptedTxids: const [],
                );
                return;
              }

              var nativeAttemptedTxids = const <String>[];
              if (_usesNativeMigrationOutbox) {
                final receipts = await _reconcileMigrationOutboxReceipts(
                  context: context,
                );
                if (receipts.unreconciledCount > 0) {
                  throw StateError(
                    'Migration cannot stop until submitted transactions are '
                    'reconciled.',
                  );
                }
                nativeAttemptedTxids = await listMigrationOutboxAttemptedTxids(
                  network: context.network,
                  accountUuid: context.accountUuid,
                  runId: expectedRunId,
                );
              }
              if (currentStatus.activeRunId != expectedRunId) {
                // A retry after the Rust transaction committed must still finish
                // wallet-lock reconciliation, but a stale UI must never revoke
                // the native credential/outbox belonging to a newer run.
                await stopMigrationRun(
                  dbPath: context.dbPath,
                  lightwalletdUrl: endpoint.normalizedLightwalletdUrl,
                  network: context.network,
                  accountUuid: context.accountUuid,
                  expectedRunId: expectedRunId,
                  nativeAttemptedTxids: nativeAttemptedTxids,
                );
                return;
              }

              try {
                await stopMigrationRun(
                  dbPath: context.dbPath,
                  lightwalletdUrl: endpoint.normalizedLightwalletdUrl,
                  network: context.network,
                  accountUuid: context.accountUuid,
                  expectedRunId: expectedRunId,
                  nativeAttemptedTxids: nativeAttemptedTxids,
                );
              } catch (stopError, stopStackTrace) {
                // A local FFI response can be lost after Rust committed. Re-read
                // the durable projection before deciding whether native work may
                // resume or still needs to be revoked.
                try {
                  final afterFailure = await _getStatusForContext(context);
                  if (afterFailure.activeRunId == expectedRunId ||
                      afterFailure.activeRunId != null) {
                    Error.throwWithStackTrace(stopError, stopStackTrace);
                  }
                } catch (statusError) {
                  if (identical(statusError, stopError)) rethrow;
                  Error.throwWithStackTrace(stopError, stopStackTrace);
                }
              }

              if (_usesNativeMigrationLifecycle) {
                try {
                  // Rust has already made the run terminal. If this reply is
                  // lost, leave native quiesced; a later idempotent stop retries
                  // only this cleanup and cannot submit the abandoned batch.
                  await revokeMigrationAccount(
                    network: context.network,
                    accountUuid: context.accountUuid,
                  );
                } catch (error, stackTrace) {
                  mayResumeBackgroundWork = false;
                  Error.throwWithStackTrace(error, stackTrace);
                }
              }
            } finally {
              if (quiesceAttempted && mayResumeBackgroundWork) {
                try {
                  await resumeBackgroundMigration();
                } catch (error) {
                  debugPrint(
                    'Failed to resume Ironwood background work after stop: '
                    '$error',
                  );
                }
              }
            }
          }),
        );
      },
    );
  }

  /// Runs the durable native transaction outbox and reconciles this account's
  /// receipts. If the native copy is missing, an existing DB-scheduled batch is
  /// restored with its bound credential before submission. The native runner
  /// is global and may service a different account; callers must re-read this
  /// account's status before interpreting the result. This never creates
  /// proofs or signs another migration batch, so it is safe to use without a
  /// signing permit.
  Future<IronwoodMigrationOutboxRunResult> recoverDueMigrationOutbox({
    required String network,
    required String accountUuid,
  }) async {
    final override = _recoverDueMigrationOutboxOverride;
    if (override != null) {
      return override(network: network, accountUuid: accountUuid);
    }
    if (!_usesNativeMigrationOutbox) {
      throw UnsupportedError(
        'Native migration outbox recovery is not available.',
      );
    }

    final dbPath = await getWalletDbPath();
    final context = _contextWithCurrentEndpoint(
      _MigrationCredentialContext(
        dbPath: dbPath,
        network: network,
        accountUuid: accountUuid,
      ),
    );
    return operationRegistry.run(
      network: network,
      accountUuid: accountUuid,
      operation: () => _serializeCredentialState(context, () async {
        await _reconcileMigrationOutboxReceipts(context: context);
        final status = await _getStatusForContext(context);
        if (status.scheduledBroadcasts.any(
          (broadcast) => broadcast.status.toLowerCase() == 'scheduled',
        )) {
          final available = await _hasPersistedMigrationOutboxBatch(
            context: context,
            status: status,
          );
          if (!available) {
            try {
              final manifest = await backgroundCredentialStore.read(
                network: context.network,
                accountUuid: context.accountUuid,
              );
              if (manifest == null) {
                throw StateError(
                  '$_credentialRecoveryRequiredError '
                  'The scheduled migration transaction is not available in '
                  'the background outbox.',
                );
              }
              if (status.activeRunId == null) {
                throw StateError(
                  'The scheduled migration transaction is not available in '
                  'the background outbox.',
                );
              }
              final resolvedManifest = await _resolveManifestContext(
                manifest,
                context,
              );
              await backgroundCredentialStore.bindExpectedRunId(
                network: context.network,
                accountUuid: context.accountUuid,
                expectedRunId: status.activeRunId!,
              );
              final credential = _MigrationCredential(
                password: resolvedManifest.credentialHex,
                saltBase64: resolvedManifest.saltBase64,
              );
              final requiredTxids = _scheduledBroadcastTxids(status);
              final restored = await _stagePersistedMigrationOutbox(
                context: context,
                credential: credential,
                expectedRunId: status.activeRunId,
                requiredTxids: requiredTxids,
                statusForStaleBatchDiscard: status,
              );
              if (restored == null &&
                  !await _requiredTxidsNowNeedInput(
                    context,
                    expectedRunId: status.activeRunId!,
                    requiredTxids: requiredTxids,
                  )) {
                throw StateError(
                  '$_credentialRecoveryRequiredError '
                  'The scheduled migration transaction could not be restored '
                  'to the background outbox.',
                );
              }
            } catch (error) {
              if (!_isUnusableMigrationCredentialError(error)) rethrow;
              throw StateError(
                '$_credentialRecoveryRequiredError '
                'The stored migration credential cannot restore the '
                'scheduled transaction.',
              );
            }
          }
        }
        final result = await runMigrationOutboxOnceNow();
        final reconciliation = await _reconcileMigrationOutboxReceipts(
          context: context,
        );
        if (result.outcome == IronwoodMigrationOutboxRunOutcome.noWork) {
          final refreshedStatus = await _getStatusForContext(context);
          final stillScheduled = refreshedStatus.scheduledBroadcasts.any(
            (broadcast) => broadcast.status.toLowerCase() == 'scheduled',
          );
          if (stillScheduled) {
            // A receipt that could not be applied leaves the DB row scheduled
            // while the native record has nothing left to send, which looks
            // identical to a missing batch from here. It is the opposite: the
            // transaction is already on the network. Reporting it as a
            // credential fault sends the user to a repair action that refuses,
            // because the credential is in fact intact.
            if (reconciliation.unreconciledCount > 0) {
              throw StateError(
                'The scheduled migration transaction was already submitted '
                'and the wallet is still recording the result. Try again in '
                'a moment.',
              );
            }
            throw StateError(
              '$_credentialRecoveryRequiredError '
              'The scheduled migration transaction is not runnable in the '
              'background outbox.',
            );
          }
        }
        return result;
      }),
    );
  }

  /// Restores native migration work after an explicit lifecycle or
  /// sync-completion recovery point.
  ///
  /// Ordinary status reads intentionally do not schedule native work. Keeping
  /// this separate prevents account-list/status refreshes from unexpectedly
  /// restarting preparation while the wallet DB is being mutated.
  Future<void> resumeBackgroundPreparationIfNeeded({
    required String network,
    required String accountUuid,
  }) async {
    if (!_usesNativePreparation || !isMobile()) return;

    final dbPath = await getWalletDbPath();
    final context = _MigrationCredentialContext(
      dbPath: dbPath,
      network: network,
      accountUuid: accountUuid,
    );
    await operationRegistry.run(
      network: context.network,
      accountUuid: context.accountUuid,
      operation: () => _serializeCredentialState(context, () async {
        final status = await _getStatusForContext(context);
        await _reconcileBackgroundCredential(context: context, status: status);
        if (_usesNativeMigrationOutbox &&
            status.proofReady == true &&
            status.activeRunId != null) {
          await recordVerifiedProofReadiness(
            network: context.network,
            accountUuid: context.accountUuid,
            runId: status.activeRunId!,
            observedHeight: status.nextActionHeight ?? 0,
          );
        }
        await _resumeBoundBackgroundPreparationIfNeeded(
          context: context,
          status: status,
        );
      }),
    );
  }

  Future<rust_sync.OrchardMigrationPrivatePlan?> privatePlan({
    required String network,
    required String accountUuid,
  }) async {
    return operationRegistry.run(
      network: network,
      accountUuid: accountUuid,
      operation: () async {
        final dbPath = await getWalletDbPath();
        return getPrivatePlan(
          dbPath: dbPath,
          network: network,
          accountUuid: accountUuid,
        );
      },
    );
  }

  Future<rust_sync.OrchardMigrationImmediatePlan?> immediatePlan({
    required String network,
    required String accountUuid,
  }) async {
    return operationRegistry.run(
      network: network,
      accountUuid: accountUuid,
      operation: () async {
        final dbPath = await getWalletDbPath();
        return getImmediatePlan(
          dbPath: dbPath,
          network: network,
          accountUuid: accountUuid,
        );
      },
    );
  }

  Future<String> pendingTxSaltBase64({
    required String network,
    required String accountUuid,
  }) {
    return secureStore.getOrCreateIronwoodMigrationPendingTxSaltBase64(
      network: network,
      accountUuid: accountUuid,
    );
  }

  Future<rust_sync.IronwoodMigrationResult> startSoftwarePrivateMigration({
    required String accountUuid,
    required List<rust_sync.MigrationScheduledTransfer> approvedSchedule,
  }) async {
    final secretGeneration = secureStore.sessionGeneration;
    final dbPath = await getWalletDbPath();
    final endpoint = await _readyEndpoint();
    final context = _MigrationCredentialContext(
      dbPath: dbPath,
      network: endpoint.networkName,
      accountUuid: accountUuid,
      lightwalletdUrl: endpoint.normalizedLightwalletdUrl,
    );

    if (isMacOS()) {
      return _runCredentialOperation(
        context: context,
        secretGeneration: secretGeneration,
        mayCreateRun: true,
        operation: (credential) => startMacosSoftwareMigration(
          dbPath: dbPath,
          lightwalletdUrl: endpoint.normalizedLightwalletdUrl,
          network: endpoint.networkName,
          accountUuid: accountUuid,
          password: credential.password,
          saltBase64: credential.saltBase64,
          approvedSchedule: approvedSchedule,
        ),
      );
    }

    final result = await _runCredentialOperation(
      context: context,
      secretGeneration: secretGeneration,
      mayCreateRun: true,
      onCurrentStatus: _reconcileBackgroundPreparationBestEffort,
      operation: (credential) async {
        final mnemonicBytes = await getMnemonicBytesForAccount(accountUuid);
        if (mnemonicBytes == null || mnemonicBytes.isEmpty) {
          throw Exception('Mnemonic not found for the migration account.');
        }

        late final Future<rust_sync.IronwoodMigrationResult> resultFuture;
        try {
          _checkLinuxSecretOperation(secretGeneration, context);
          resultFuture = startSoftwareMigration(
            dbPath: dbPath,
            lightwalletdUrl: endpoint.normalizedLightwalletdUrl,
            network: endpoint.networkName,
            accountUuid: accountUuid,
            mnemonicBytes: mnemonicBytes,
            password: credential.password,
            saltBase64: credential.saltBase64,
            approvedSchedule: approvedSchedule,
          );
        } finally {
          mnemonicBytes.fillRange(0, mnemonicBytes.length, 0);
        }
        return resultFuture;
      },
    );
    return result;
  }

  /// Directly moves spendable Orchard notes to Ironwood in one foreground
  /// transaction. Immediate migration has no denomination stages, schedule,
  /// background credential, or migration outbox.
  Future<rust_sync.IronwoodMigrationResult> startSoftwareImmediateMigration({
    required String accountUuid,
    required rust_sync.OrchardMigrationImmediatePlan approvedPlan,
  }) async {
    final secretGeneration = secureStore.sessionGeneration;
    final dbPath = await getWalletDbPath();
    final endpoint = await _readyEndpoint();
    final context = _MigrationCredentialContext(
      dbPath: dbPath,
      network: endpoint.networkName,
      accountUuid: accountUuid,
      lightwalletdUrl: endpoint.normalizedLightwalletdUrl,
    );

    try {
      return await operationRegistry.run(
        network: context.network,
        accountUuid: context.accountUuid,
        operation: () async {
          _checkLinuxSecretOperation(secretGeneration, context);
          final mnemonicBytes = await getMnemonicBytesForAccount(accountUuid);
          if (mnemonicBytes == null || mnemonicBytes.isEmpty) {
            throw Exception('Mnemonic not found for the migration account.');
          }
          try {
            _checkLinuxSecretOperation(secretGeneration, context);
            return await startImmediateMigration(
              dbPath: dbPath,
              lightwalletdUrl: endpoint.normalizedLightwalletdUrl,
              network: endpoint.networkName,
              accountUuid: accountUuid,
              mnemonicBytes: mnemonicBytes,
              approvedTotalInputZatoshi: approvedPlan.totalInputZatoshi,
              approvedFeeZatoshi: approvedPlan.feeZatoshi,
              approvedMigratedZatoshi: approvedPlan.migratedZatoshi,
              approvedInputNoteCount: approvedPlan.inputNoteCount,
            );
          } finally {
            mnemonicBytes.fillRange(0, mnemonicBytes.length, 0);
          }
        },
      );
    } catch (_) {
      rethrow;
    }
  }

  /// [walletOpenTipHeight] is the authoritative tip observed at desktop
  /// wallet-open epoch entry; it floors the Rust post-accept wallet-overdue
  /// redraw (see `broadcast_one_due_orchard_migration_transaction`).
  Future<rust_sync.IronwoodMigrationResult> continueSoftwarePrivateMigration({
    required String accountUuid,
    bool prepareNextProof = true,
    int? walletOpenTipHeight,
  }) async {
    final secretGeneration = secureStore.sessionGeneration;
    final dbPath = await getWalletDbPath();
    final endpoint = await _readyEndpoint();
    final context = _MigrationCredentialContext(
      dbPath: dbPath,
      network: endpoint.networkName,
      accountUuid: accountUuid,
      lightwalletdUrl: endpoint.normalizedLightwalletdUrl,
    );

    final rust_sync.IronwoodMigrationResult broadcastResult;
    if (_usesNativeMigrationOutbox) {
      broadcastResult = await _runCredentialOperation(
        context: context,
        secretGeneration: secretGeneration,
        mayCreateRun: false,
        prepareOutboxAfterOperation: false,
        onCurrentStatus: isHardwareAccount(accountUuid)
            ? null
            : _reconcileBackgroundPreparationBestEffort,
        operation: (credential) => prepareMigrationOutbox(
          dbPath: dbPath,
          lightwalletdUrl: endpoint.normalizedLightwalletdUrl,
          network: endpoint.networkName,
          accountUuid: accountUuid,
          password: credential.password,
          saltBase64: credential.saltBase64,
        ),
      );
    } else {
      broadcastResult = await _runCredentialOperation(
        context: context,
        secretGeneration: secretGeneration,
        mayCreateRun: false,
        operation: (credential) => broadcastDueMigration(
          dbPath: dbPath,
          lightwalletdUrl: endpoint.normalizedLightwalletdUrl,
          network: endpoint.networkName,
          accountUuid: accountUuid,
          password: credential.password,
          saltBase64: credential.saltBase64,
          walletOpenTipHeight: walletOpenTipHeight,
        ),
      );
    }
    final isHardware = isHardwareAccount(accountUuid);
    if (!prepareNextProof ||
        isHardware ||
        broadcastResult.status != kIronwoodMigrationReadyToMigratePhase) {
      return broadcastResult;
    }

    // The final child can become confirmed after the due-broadcast operation
    // decides that another proof batch may be prepared but before it returns to
    // Dart. Re-read the durable run state before creating that batch so a
    // completed migration is not restarted with an already-drained wallet.
    final currentStatus = await readOnlyStatus(
      network: endpoint.networkName,
      accountUuid: accountUuid,
    );
    if (currentStatus.activeRunId == null ||
        currentStatus.phase != kIronwoodMigrationReadyToMigratePhase) {
      return broadcastResult;
    }

    if (isMacOS()) {
      return _runCredentialOperation(
        context: context,
        secretGeneration: secretGeneration,
        mayCreateRun: true,
        operation: (credential) => startMacosSoftwareMigration(
          dbPath: dbPath,
          lightwalletdUrl: endpoint.normalizedLightwalletdUrl,
          network: endpoint.networkName,
          accountUuid: accountUuid,
          password: credential.password,
          saltBase64: credential.saltBase64,
          approvedSchedule: const [],
        ),
      );
    }

    return _runCredentialOperation(
      context: context,
      secretGeneration: secretGeneration,
      mayCreateRun: true,
      operation: (credential) async {
        final mnemonicBytes = await getMnemonicBytesForAccount(accountUuid);
        if (mnemonicBytes == null || mnemonicBytes.isEmpty) {
          throw Exception('Mnemonic not found for the migration account.');
        }
        try {
          _checkLinuxSecretOperation(secretGeneration, context);
          return await startSoftwareMigration(
            dbPath: dbPath,
            lightwalletdUrl: endpoint.normalizedLightwalletdUrl,
            network: endpoint.networkName,
            accountUuid: accountUuid,
            mnemonicBytes: mnemonicBytes,
            password: credential.password,
            saltBase64: credential.saltBase64,
            approvedSchedule: const [],
          );
        } finally {
          mnemonicBytes.fillRange(0, mnemonicBytes.length, 0);
        }
      },
    );
  }

  Future<bool> retryPrivateMigrationInBackground({
    required String accountUuid,
  }) async {
    if (!supportsBackgroundMigrationRetry) return false;

    final dbPath = await getWalletDbPath();
    final endpoint = getEndpoint();
    final context = _MigrationCredentialContext(
      dbPath: dbPath,
      network: endpoint.networkName,
      accountUuid: accountUuid,
      lightwalletdUrl: endpoint.normalizedLightwalletdUrl,
    );
    return operationRegistry.run(
      network: context.network,
      accountUuid: context.accountUuid,
      operation: () => _serializeCredentialState(context, () async {
        final status = await _getStatusForContext(context);
        final activeRunId = status.activeRunId;
        if (activeRunId == null) return false;

        final manifest = await backgroundCredentialStore.read(
          network: context.network,
          accountUuid: context.accountUuid,
        );
        if (manifest == null) {
          return _recoverPersistedMigrationOutbox(
            context: context,
            status: status,
          );
        }
        await _resolveManifestContext(manifest, context);
        await backgroundCredentialStore.bindExpectedRunId(
          network: context.network,
          accountUuid: context.accountUuid,
          expectedRunId: activeRunId,
        );

        if (_usesNativeMigrationOutbox) {
          final credential = _MigrationCredential(
            password: manifest.credentialHex,
            saltBase64: manifest.saltBase64,
          );
          await _reconcileMigrationOutboxReceipts(context: context);
          final refresh = await _refreshMigrationOutbox(
            context: context,
            credential: credential,
            prepare: true,
            statusForStaleBatchDiscard: status,
          );
          return refresh.staged;
        }

        final scheduled = await scheduleBackgroundMigration();
        if (scheduled) {
          _scheduledBackgroundMigrations.add(_credentialKey(context));
        }
        return scheduled;
      }),
    );
  }

  Future<void> recoverSoftwarePrivateMigration({
    required String accountUuid,
  }) async {
    if (!_usesNativeMigrationOutbox || isHardwareAccount(accountUuid)) {
      throw StateError(
        'Ironwood migration credential recovery is only available for '
        'software accounts on mobile.',
      );
    }

    final dbPath = await getWalletDbPath();
    final endpoint = await _readyEndpoint();
    final context = _MigrationCredentialContext(
      dbPath: dbPath,
      network: endpoint.networkName,
      accountUuid: accountUuid,
      lightwalletdUrl: endpoint.normalizedLightwalletdUrl,
    );

    await operationRegistry.run(
      network: context.network,
      accountUuid: context.accountUuid,
      operation: () => _serializeCredentialState(context, () async {
        final oldStatus = await _getStatusForContext(context);
        final oldRunId = oldStatus.activeRunId;
        if (oldRunId == null) {
          throw StateError('There is no active Ironwood migration to recover.');
        }
        final requiredTxids = _scheduledBroadcastTxids(oldStatus);
        IronwoodMigrationBackgroundCredentialManifest? existingManifest;
        var existingCredentialIsUnusable = false;
        // Set only when the stored credential still exports this run and covers
        // every scheduled transaction. Reading the credential is the only work
        // inside the classifying `try`: the side effects below must never be
        // reinterpreted as a credential fault.
        _MigrationCredential? usableCredential;
        try {
          existingManifest = await backgroundCredentialStore.read(
            network: context.network,
            accountUuid: context.accountUuid,
          );
          if (existingManifest != null) {
            final resolvedManifest = await _resolveManifestContext(
              existingManifest,
              context,
            );
            await backgroundCredentialStore.bindExpectedRunId(
              network: context.network,
              accountUuid: context.accountUuid,
              expectedRunId: oldRunId,
            );
            final batch = await exportMigrationOutbox(
              dbPath: context.dbPath,
              network: context.network,
              accountUuid: context.accountUuid,
              password: resolvedManifest.credentialHex,
              saltBase64: resolvedManifest.saltBase64,
            );
            final exportedTxids =
                batch?.items
                    .map((item) => item.txidHex.toLowerCase())
                    .toSet() ??
                const <String>{};
            if (batch == null) {
              if (await _requiredTxidsNowNeedInput(
                context,
                expectedRunId: oldRunId,
                requiredTxids: requiredTxids,
              )) {
                return;
              }
              existingCredentialIsUnusable = true;
            } else if (batch.runId != oldRunId ||
                !exportedTxids.containsAll(
                  await _stillScheduledTxids(context, requiredTxids),
                )) {
              existingCredentialIsUnusable = true;
            } else {
              usableCredential = _MigrationCredential(
                password: resolvedManifest.credentialHex,
                saltBase64: resolvedManifest.saltBase64,
              );
            }
          }
        } catch (error) {
          if (!_isUnusableMigrationCredentialError(error)) rethrow;
          existingCredentialIsUnusable = true;
        }
        if (usableCredential != null) {
          if (await _hasPersistedMigrationOutboxBatch(
            context: context,
            status: oldStatus,
          )) {
            // Nothing is missing: the credential opens this run and the native
            // batch is staged. Rebuilding here would revoke a healthy batch and,
            // on a failed restage, fall through to retiring the run.
            throw StateError(
              'The active Ironwood migration still has a usable credential.',
            );
          }
          // Same-run restage. A stale record is discarded on demand rather than
          // revoking the account scope, which would delete the very credential
          // this restage depends on. A failed restage leaves the DB run intact
          // for the rebuild below.
          final restored = await _stagePersistedMigrationOutbox(
            context: context,
            credential: usableCredential,
            expectedRunId: oldRunId,
            requiredTxids: requiredTxids,
            statusForStaleBatchDiscard: oldStatus,
          );
          if (restored == null) {
            if (await _requiredTxidsNowNeedInput(
              context,
              expectedRunId: oldRunId,
              requiredTxids: requiredTxids,
            )) {
              return;
            }
            existingCredentialIsUnusable = true;
          } else {
            await runMigrationOutboxOnceNow();
            await _reconcileMigrationOutboxReceipts(context: context);
            return;
          }
        }
        if (existingManifest == null &&
            !existingCredentialIsUnusable &&
            await _recoverPersistedMigrationOutbox(
              context: context,
              status: oldStatus,
            )) {
          return;
        }

        final mnemonicBytes = await getMnemonicBytesForAccount(accountUuid);
        if (mnemonicBytes == null || mnemonicBytes.isEmpty) {
          throw StateError('Mnemonic not found for the migration account.');
        }

        try {
          // Revocation stops native delivery first. Rust then checks every
          // remaining scheduled transaction against lightwalletd before it
          // unlocks the old run for a rebuild.
          await revokeMigrationAccount(
            network: context.network,
            accountUuid: context.accountUuid,
          );
          await retireUnbroadcastMigration(
            dbPath: context.dbPath,
            lightwalletdUrl: endpoint.normalizedLightwalletdUrl,
            network: context.network,
            accountUuid: context.accountUuid,
            expectedRunId: oldRunId,
          );

          final manifest = await backgroundCredentialStore.prepare(
            network: context.network,
            accountUuid: context.accountUuid,
            dbPath: context.dbPath,
            lightwalletdUrl: endpoint.normalizedLightwalletdUrl,
          );
          final credential = _MigrationCredential(
            password: manifest.credentialHex,
            saltBase64: manifest.saltBase64,
          );

          Object? startError;
          StackTrace? startStackTrace;
          try {
            await startSoftwareMigration(
              dbPath: context.dbPath,
              lightwalletdUrl: endpoint.normalizedLightwalletdUrl,
              network: context.network,
              accountUuid: context.accountUuid,
              mnemonicBytes: mnemonicBytes,
              password: credential.password,
              saltBase64: credential.saltBase64,
              approvedSchedule: const [],
            );
          } catch (error, stackTrace) {
            startError = error;
            startStackTrace = stackTrace;
          }

          final currentStatus = await _getStatusForContext(context);
          await _reconcileBackgroundCredential(
            context: context,
            status: currentStatus,
          );
          await _reconcileBackgroundPreparationBestEffort(currentStatus);
          if (currentStatus.activeRunId != null &&
              currentStatus.phase !=
                  kIronwoodMigrationWaitingDenomConfirmationsPhase) {
            await _refreshMigrationOutbox(
              context: context,
              credential: credential,
              prepare: true,
              statusForStaleBatchDiscard: currentStatus,
            );
          }
          if (startError != null) {
            Error.throwWithStackTrace(startError, startStackTrace!);
          }
        } finally {
          mnemonicBytes.fillRange(0, mnemonicBytes.length, 0);
        }
      }),
    );
  }

  /// Prepares one signing session containing both denomination splits and their
  /// dependent Ironwood migration transactions.
  Future<rust_sync.KeystoneMigrationSigningRequest>
  prepareKeystoneSingleQrPrivateMigration({
    required String accountUuid,
    required List<rust_sync.MigrationScheduledTransfer> approvedSchedule,
  }) async {
    final dbPath = await getWalletDbPath();
    final endpoint = getEndpoint();
    return operationRegistry.run(
      network: endpoint.networkName,
      accountUuid: accountUuid,
      operation: () => prepareKeystoneSingleQrMigration(
        dbPath: dbPath,
        network: endpoint.networkName,
        accountUuid: accountUuid,
        approvedSchedule: approvedSchedule,
      ),
    );
  }

  Future<rust_sync.KeystoneMigrationSigningRequest>
  prepareKeystoneDenominationPrivateMigration({
    required String accountUuid,
    required List<rust_sync.MigrationScheduledTransfer> approvedSchedule,
  }) async {
    final dbPath = await getWalletDbPath();
    final endpoint = getEndpoint();
    return operationRegistry.run(
      network: endpoint.networkName,
      accountUuid: accountUuid,
      operation: () => prepareKeystoneDenominationMigration(
        dbPath: dbPath,
        network: endpoint.networkName,
        accountUuid: accountUuid,
        approvedSchedule: approvedSchedule,
      ),
    );
  }

  Future<rust_sync.KeystoneMigrationSigningRequest>
  prepareKeystoneImmediateMigrationRequest({
    required String accountUuid,
    required rust_sync.OrchardMigrationImmediatePlan approvedPlan,
  }) => _prepareHardwareImmediateMigrationRequest(
    accountUuid: accountUuid,
    approvedPlan: approvedPlan,
    keystoneBatch: true,
  );

  /// Ledger signs the standard signer view: Keystone's batch view drops the
  /// `alpha` of preauthorized padding spends, which Ledger needs.
  Future<rust_sync.KeystoneMigrationSigningRequest>
  prepareLedgerImmediateMigrationRequest({
    required String accountUuid,
    required rust_sync.OrchardMigrationImmediatePlan approvedPlan,
  }) => _prepareHardwareImmediateMigrationRequest(
    accountUuid: accountUuid,
    approvedPlan: approvedPlan,
    keystoneBatch: false,
  );

  /// Prepares the single Immediate-migration PCZT for an external signer.
  ///
  /// The Rust bridge still uses the historical `Keystone*` wire structs for
  /// both hardware signers.
  Future<rust_sync.KeystoneMigrationSigningRequest>
  _prepareHardwareImmediateMigrationRequest({
    required String accountUuid,
    required rust_sync.OrchardMigrationImmediatePlan approvedPlan,
    required bool keystoneBatch,
  }) async {
    final dbPath = await getWalletDbPath();
    final endpoint = getEndpoint();
    return operationRegistry.run(
      network: endpoint.networkName,
      accountUuid: accountUuid,
      operation: () => prepareKeystoneImmediateMigration(
        dbPath: dbPath,
        network: endpoint.networkName,
        accountUuid: accountUuid,
        approvedTotalInputZatoshi: approvedPlan.totalInputZatoshi,
        approvedFeeZatoshi: approvedPlan.feeZatoshi,
        approvedMigratedZatoshi: approvedPlan.migratedZatoshi,
        approvedInputNoteCount: approvedPlan.inputNoteCount,
        keystoneBatch: keystoneBatch,
      ),
    );
  }

  /// Builds the Immediate migration for a Vizor Vault account to sign as one
  /// QR round. Proofs start now; [completeVaultImmediateMigration] sends it.
  Future<rust_vault.VaultPayment> prepareVaultImmediateMigration({
    required String accountUuid,
    required rust_sync.OrchardMigrationImmediatePlan approvedPlan,
    required VaultRequestQrProfile qrProfile,
  }) async {
    final dbPath = await getWalletDbPath();
    final endpoint = getEndpoint();
    return operationRegistry.run(
      network: endpoint.networkName,
      accountUuid: accountUuid,
      operation: () => rust_vault.prepareVaultImmediateMigration(
        dbPath: dbPath,
        network: endpoint.networkName,
        accountUuid: accountUuid,
        approvedTotalInputZatoshi: approvedPlan.totalInputZatoshi,
        approvedFeeZatoshi: approvedPlan.feeZatoshi,
        approvedMigratedZatoshi: approvedPlan.migratedZatoshi,
        approvedInputNoteCount: approvedPlan.inputNoteCount,
        qrProfile: qrProfile,
      ),
    );
  }

  /// Sends a migration Vault has signed, once its proofs are ready. Like
  /// Ledger's, the proof wait runs outside the account's operation queue, so
  /// deletion and status reads do not wait for it.
  Future<rust_sync.IronwoodMigrationResult> completeVaultImmediateMigration({
    required String accountUuid,
    required rust_vault.VaultPayment payment,
    Duration proofPollInterval = const Duration(seconds: 1),
  }) async {
    await waitForHardwareMigrationProofs(
      requestId: payment.migrationRequestId(),
      loadProofStatus: hardwareMigrationProofStatus,
      pollInterval: proofPollInterval,
    );
    final endpoint = await _readyEndpoint();
    return operationRegistry.run(
      network: endpoint.networkName,
      accountUuid: accountUuid,
      operation: () => payment.completeMigration(
        lightwalletdUrl: endpoint.normalizedLightwalletdUrl,
      ),
    );
  }

  /// Releases a Vault Immediate migration's request and input lock inside the
  /// account's operation queue, as [discardHardwareMigrationRequest] does for
  /// Keystone and Ledger. A failure is the caller's to show.
  Future<void> discardVaultImmediateMigration({
    required String accountUuid,
    required rust_vault.VaultPayment payment,
  }) {
    final endpoint = getEndpoint();
    return operationRegistry.run(
      network: endpoint.networkName,
      accountUuid: accountUuid,
      operation: payment.cancel,
    );
  }

  Future<rust_sync.IronwoodMigrationResult>
  completeKeystoneImmediateMigrationRequest({
    required String accountUuid,
    required String requestId,
    required List<rust_sync.KeystoneSignedMigrationMessage> signedMessages,
  }) => completeHardwareImmediateMigrationRequest(
    accountUuid: accountUuid,
    requestId: requestId,
    signedMessages: signedMessages,
  );

  Future<rust_sync.IronwoodMigrationResult>
  completeHardwareImmediateMigrationRequest({
    required String accountUuid,
    required String requestId,
    required List<rust_sync.KeystoneSignedMigrationMessage> signedMessages,
  }) async {
    final dbPath = await getWalletDbPath();
    final endpoint = await _readyEndpoint();
    return operationRegistry.run(
      network: endpoint.networkName,
      accountUuid: accountUuid,
      operation: () => completeKeystoneImmediateMigration(
        dbPath: dbPath,
        lightwalletdUrl: endpoint.normalizedLightwalletdUrl,
        network: endpoint.networkName,
        accountUuid: accountUuid,
        requestId: requestId,
        signedMessages: signedMessages,
      ),
    );
  }

  Future<String> savePrivateMigrationDraft({
    required String accountUuid,
    required List<rust_sync.MigrationScheduledTransfer> approvedSchedule,
  }) async {
    final dbPath = await getWalletDbPath();
    final endpoint = await _readyEndpoint();
    final context = _MigrationCredentialContext(
      dbPath: dbPath,
      network: endpoint.networkName,
      accountUuid: accountUuid,
      lightwalletdUrl: endpoint.normalizedLightwalletdUrl,
    );
    return _runCredentialOperation(
      context: context,
      mayCreateRun: true,
      prepareOutboxAfterOperation: false,
      operation: (_) => createPrivateMigrationDraft(
        dbPath: dbPath,
        network: endpoint.networkName,
        accountUuid: accountUuid,
        approvedSchedule: approvedSchedule,
      ),
    );
  }

  Future<rust_sync.IronwoodMigrationResult>
  completeKeystoneSingleQrPrivateMigration({
    required String accountUuid,
    required String requestId,
    required List<rust_sync.KeystoneSignedMigrationMessage> signedMessages,
  }) async {
    final dbPath = await getWalletDbPath();
    final endpoint = await _readyEndpoint();
    final context = _MigrationCredentialContext(
      dbPath: dbPath,
      network: endpoint.networkName,
      accountUuid: accountUuid,
      lightwalletdUrl: endpoint.normalizedLightwalletdUrl,
    );

    return _runCredentialOperation(
      context: context,
      mayCreateRun: true,
      onCurrentStatus: _reconcileBackgroundPreparationBestEffort,
      operation: (credential) => completeKeystoneSingleQrMigration(
        dbPath: dbPath,
        lightwalletdUrl: endpoint.normalizedLightwalletdUrl,
        network: endpoint.networkName,
        accountUuid: accountUuid,
        requestId: requestId,
        signedMessages: signedMessages,
        password: credential.password,
        saltBase64: credential.saltBase64,
      ),
    );
  }

  Future<rust_sync.IronwoodMigrationResult>
  completeKeystoneDenominationPrivateMigration({
    required String accountUuid,
    required String requestId,
    required List<rust_sync.KeystoneSignedMigrationMessage> signedMessages,
    required List<rust_sync.MigrationScheduledTransfer> approvedSchedule,
  }) async {
    final dbPath = await getWalletDbPath();
    final endpoint = await _readyEndpoint();
    final context = _MigrationCredentialContext(
      dbPath: dbPath,
      network: endpoint.networkName,
      accountUuid: accountUuid,
      lightwalletdUrl: endpoint.normalizedLightwalletdUrl,
    );

    return _runCredentialOperation(
      context: context,
      mayCreateRun: true,
      onCurrentStatus: _reconcileBackgroundPreparationBestEffort,
      operation: (credential) => completeKeystoneDenominationMigration(
        dbPath: dbPath,
        lightwalletdUrl: endpoint.normalizedLightwalletdUrl,
        network: endpoint.networkName,
        accountUuid: accountUuid,
        requestId: requestId,
        signedMessages: signedMessages,
        password: credential.password,
        saltBase64: credential.saltBase64,
        approvedSchedule: approvedSchedule,
      ),
    );
  }

  Future<rust_sync.KeystoneMigrationSigningRequest>
  prepareKeystoneBatchPrivateMigration({required String accountUuid}) async {
    final dbPath = await getWalletDbPath();
    final endpoint = getEndpoint();
    return operationRegistry.run(
      network: endpoint.networkName,
      accountUuid: accountUuid,
      operation: () => prepareKeystoneBatchMigration(
        dbPath: dbPath,
        network: endpoint.networkName,
        accountUuid: accountUuid,
      ),
    );
  }

  Future<rust_sync.IronwoodMigrationResult>
  completeKeystoneBatchPrivateMigration({
    required String accountUuid,
    required String requestId,
    required List<rust_sync.KeystoneSignedMigrationMessage> signedMessages,
  }) async {
    final dbPath = await getWalletDbPath();
    final endpoint = await _readyEndpoint();
    final context = _MigrationCredentialContext(
      dbPath: dbPath,
      network: endpoint.networkName,
      accountUuid: accountUuid,
      lightwalletdUrl: endpoint.normalizedLightwalletdUrl,
    );

    return _runCredentialOperation(
      context: context,
      mayCreateRun: true,
      operation: (credential) => completeKeystoneBatchMigration(
        dbPath: dbPath,
        network: endpoint.networkName,
        accountUuid: accountUuid,
        requestId: requestId,
        signedMessages: signedMessages,
        password: credential.password,
        saltBase64: credential.saltBase64,
      ),
    );
  }

  Future<T> _runCredentialOperation<T>({
    required _MigrationCredentialContext context,
    required bool mayCreateRun,
    int? secretGeneration,
    required Future<T> Function(_MigrationCredential credential) operation,
    bool prepareOutboxAfterOperation = true,
    Future<void> Function(rust_sync.MigrationStatus status)? onCurrentStatus,
  }) async {
    final generation = secretGeneration ?? secureStore.sessionGeneration;
    return operationRegistry.run(
      network: context.network,
      accountUuid: context.accountUuid,
      operation: () async {
        if (!isMobile()) {
          _checkLinuxSecretOperation(generation, context);
          final credential = await _legacyCredential(context);
          _checkLinuxSecretOperation(generation, context);
          return operation(credential);
        }

        return _serializeCredentialState(context, () async {
          final initialStatus = await _getStatusForContext(context);
          final credential = await _selectMobileCredential(
            context: context,
            status: initialStatus,
            mayCreateRun: mayCreateRun,
          );
          if (_usesNativeMigrationOutbox) {
            await _reconcileMigrationOutboxReceipts(context: context);
          }

          late T result;
          Object? operationError;
          StackTrace? operationStackTrace;
          try {
            result = await operation(credential);
          } catch (error, stackTrace) {
            operationError = error;
            operationStackTrace = stackTrace;
          }

          if (_usesNativeMigrationOutbox) {
            try {
              await _reconcileMigrationOutboxReceipts(context: context);
            } catch (error, stackTrace) {
              if (operationError == null) {
                operationError = error;
                operationStackTrace = stackTrace;
              } else {
                debugPrint(
                  'Failed to reconcile Ironwood migration outbox receipts '
                  'after an operation error: $error',
                );
              }
            }
          }

          rust_sync.MigrationStatus currentStatus;
          try {
            currentStatus = await _getStatusForContext(context);
          } catch (_) {
            if (operationError != null) {
              Error.throwWithStackTrace(operationError, operationStackTrace!);
            }
            rethrow;
          }
          await _reconcileBackgroundCredential(
            context: context,
            status: currentStatus,
          );
          // Register continued preparation as soon as the durable run enters
          // its confirmation phase. Waiting until outbox refresh completes can
          // miss the last foreground execution window when the app is hidden.
          await onCurrentStatus?.call(currentStatus);
          final waitingForDenominationConfirmations =
              currentStatus.phase ==
                  kIronwoodMigrationWaitingDenomConfirmationsPhase ||
              currentStatus.phase ==
                  kIronwoodMigrationAwaitingPreparationPhase ||
              currentStatus.phase ==
                  kIronwoodMigrationAwaitingDenominationSignaturePhase;
          if (_usesNativeMigrationOutbox &&
              currentStatus.activeRunId != null &&
              !waitingForDenominationConfirmations) {
            try {
              final outboxRefresh = await _refreshMigrationOutbox(
                context: context,
                credential: credential,
                prepare: prepareOutboxAfterOperation,
                statusForStaleBatchDiscard: currentStatus,
              );
              if ((prepareOutboxAfterOperation && onCurrentStatus != null) ||
                  outboxRefresh.reconciledReceipt) {
                currentStatus = await _getStatusForContext(context);
                await _reconcileBackgroundCredential(
                  context: context,
                  status: currentStatus,
                );
              }
            } catch (error) {
              if (operationError == null) rethrow;
              debugPrint(
                'Failed to refresh Ironwood migration outbox after an '
                'operation error: $error',
              );
            }
          }
          if (operationError != null) {
            Error.throwWithStackTrace(operationError, operationStackTrace!);
          }
          return result;
        });
      },
    );
  }

  Future<_MigrationCredential> _selectMobileCredential({
    required _MigrationCredentialContext context,
    required rust_sync.MigrationStatus status,
    required bool mayCreateRun,
  }) async {
    final activeRunId = status.activeRunId;
    if (activeRunId != null) {
      var manifest = await backgroundCredentialStore.read(
        network: context.network,
        accountUuid: context.accountUuid,
      );
      final isUnstartedDraft =
          status.phase == kIronwoodMigrationAwaitingPreparationPhase ||
          status.phase == kIronwoodMigrationAwaitingDenominationSignaturePhase;
      if (manifest == null && mayCreateRun && isUnstartedDraft) {
        manifest = await backgroundCredentialStore.prepare(
          network: context.network,
          accountUuid: context.accountUuid,
          dbPath: context.dbPath,
          lightwalletdUrl: context.lightwalletdUrl!,
        );
      }
      if (manifest == null) {
        if (_usesNativeMigrationOutbox) {
          await _recoverPersistedMigrationOutbox(
            context: context,
            status: status,
          );
        }
        throw StateError(
          '$_credentialRecoveryRequiredError '
          'Vizor will only continue transactions preserved in the verified '
          'native migration outbox.',
        );
      }
      final resolvedManifest = await _resolveManifestContext(manifest, context);
      await backgroundCredentialStore.bindExpectedRunId(
        network: context.network,
        accountUuid: context.accountUuid,
        expectedRunId: activeRunId,
      );
      return _MigrationCredential(
        password: resolvedManifest.credentialHex,
        saltBase64: resolvedManifest.saltBase64,
      );
    }

    await _reconcileBackgroundCredential(context: context, status: status);
    if (!mayCreateRun) return _legacyCredential(context);
    final manifest = await backgroundCredentialStore.prepare(
      network: context.network,
      accountUuid: context.accountUuid,
      dbPath: context.dbPath,
      lightwalletdUrl: context.lightwalletdUrl!,
    );
    return _MigrationCredential(
      password: manifest.credentialHex,
      saltBase64: manifest.saltBase64,
    );
  }

  Future<bool> _recoverPersistedMigrationOutbox({
    required _MigrationCredentialContext context,
    required rust_sync.MigrationStatus status,
  }) async {
    if (!await _recoverPersistedMigrationOutboxBatch(
      context: context,
      status: status,
    )) {
      return false;
    }

    await runMigrationOutboxOnceNow();
    await _reconcileMigrationOutboxReceipts(context: context);
    return true;
  }

  Future<bool> _recoverPersistedMigrationOutboxBatch({
    required _MigrationCredentialContext context,
    required rust_sync.MigrationStatus status,
  }) async {
    final runId = status.activeRunId;
    final lightwalletdUrl = context.lightwalletdUrl;
    if (!_usesNativeMigrationOutbox ||
        runId == null ||
        lightwalletdUrl == null) {
      return false;
    }

    final expectedTxids = _migrationOutboxExpectedTxids(status);
    if (expectedTxids.isEmpty) return false;

    bool recovered;
    try {
      recovered = await recoverMigrationOutboxBatch(
        batchId: _migrationOutboxBatchId(context, runId),
        network: context.network,
        accountUuid: context.accountUuid,
        runId: runId,
        lightwalletdUrl: lightwalletdUrl,
        expectedTxids: expectedTxids,
      );
    } catch (error) {
      // A conflicting record cannot be re-armed in place. Report "not
      // recovered" so the caller falls through to credential-backed restaging,
      // which can merge the missing items back into that record.
      if (!_isConflictingOutboxBatchError(error)) rethrow;
      recovered = false;
    }
    if (!recovered) return false;

    _scheduledBackgroundMigrations.add(_credentialKey(context));
    return true;
  }

  Future<bool> _hasPersistedMigrationOutboxBatch({
    required _MigrationCredentialContext context,
    required rust_sync.MigrationStatus status,
  }) async {
    final runId = status.activeRunId;
    if (!_usesNativeMigrationOutbox || runId == null) return false;

    final expectedTxids = _migrationOutboxExpectedTxids(status);
    final requiredTxids = _scheduledBroadcastTxids(
      status,
    ).toList(growable: false);
    if (expectedTxids.isEmpty || requiredTxids.isEmpty) return false;
    try {
      return await hasMigrationOutboxBatch(
        batchId: _migrationOutboxBatchId(context, runId),
        network: context.network,
        accountUuid: context.accountUuid,
        runId: runId,
        expectedTxids: expectedTxids,
        requiredTxids: requiredTxids,
      );
    } catch (error) {
      if (!_isConflictingOutboxBatchError(error)) rethrow;
      return false;
    }
  }

  Set<String> _scheduledBroadcastTxids(rust_sync.MigrationStatus status) {
    return status.scheduledBroadcasts
        .where(
          (broadcast) =>
              broadcast.status.toLowerCase() == 'scheduled' &&
              broadcast.txidHex.isNotEmpty,
        )
        .map((broadcast) => broadcast.txidHex.toLowerCase())
        .toSet();
  }

  /// Narrows [requiredTxids] to the transactions an export is still expected
  /// to carry.
  ///
  /// Exporting is not read-only: it first re-marks due parts whose expiry no
  /// longer matches the current ZIP 318 window as `needs_resign`, and then
  /// exports only the rows that are still `scheduled`. A set captured before
  /// the export can therefore name a transaction the export legitimately
  /// dropped. Judging the credential against that stale set turned an ordinary
  /// re-sign into "this credential cannot open the run", which routes recovery
  /// into revoking the account and re-planning the migration — discarding
  /// signed children and their proofs.
  Future<Set<String>> _stillScheduledTxids(
    _MigrationCredentialContext context,
    Set<String> requiredTxids,
  ) async {
    if (requiredTxids.isEmpty) return const <String>{};
    final scheduled = _scheduledBroadcastTxids(
      await _getStatusForContext(context),
    );
    return requiredTxids.where(scheduled.contains).toSet();
  }

  /// Whether an outbox export legitimately returned no batch because every
  /// transaction it was asked to restore moved from `scheduled` to
  /// `needs_resign` during that export.
  ///
  /// Rust exposes `needs_resign` as [rust_sync.MigrationPartState.needsInput].
  /// Requiring the same run and the same txids keeps a genuinely empty or
  /// mismatched export on the credential-recovery path.
  Future<bool> _requiredTxidsNowNeedInput(
    _MigrationCredentialContext context, {
    required String expectedRunId,
    required Set<String> requiredTxids,
  }) async {
    if (requiredTxids.isEmpty) return false;
    final status = await _getStatusForContext(context);
    if (status.activeRunId != expectedRunId) return false;
    final needsInputTxids = status.parts
        .where((part) => part.state == rust_sync.MigrationPartState.needsInput)
        .map((part) => part.txidHex?.toLowerCase())
        .whereType<String>()
        .toSet();
    return needsInputTxids.containsAll(requiredTxids);
  }

  List<String> _migrationOutboxExpectedTxids(rust_sync.MigrationStatus status) {
    return <String>{
      for (final part in status.parts)
        if (part.txidHex case final txid? when txid.isNotEmpty)
          txid.toLowerCase(),
      for (final scheduled in status.scheduledBroadcasts)
        if (scheduled.txidHex.isNotEmpty) scheduled.txidHex.toLowerCase(),
    }.toList(growable: false);
  }

  _MigrationCredentialContext _contextWithCurrentEndpoint(
    _MigrationCredentialContext context,
  ) {
    if (context.lightwalletdUrl != null) return context;
    try {
      final endpoint = getEndpoint();
      if (endpoint.networkName != context.network) return context;
      return _MigrationCredentialContext(
        dbPath: context.dbPath,
        network: context.network,
        accountUuid: context.accountUuid,
        lightwalletdUrl: endpoint.normalizedLightwalletdUrl,
      );
    } catch (_) {
      return context;
    }
  }

  void _checkLinuxSecretOperation(
    int generation,
    _MigrationCredentialContext context,
  ) {
    if (!secureStore.enforcesSessionGeneration) return;
    if (!isRequestCurrent() ||
        keyringCoordinator.hasPendingMutation ||
        !secureStore.isSessionGenerationCurrent(generation) ||
        !secureStore.hasSessionPassword ||
        operationRegistry.isRevoked(
          network: context.network,
          accountUuid: context.accountUuid,
        )) {
      throw const SecureStorageSessionChangedException();
    }
  }

  Future<_MigrationCredential> _legacyCredential(
    _MigrationCredentialContext context,
  ) async {
    return _MigrationCredential(
      password: getSessionPassword(),
      saltBase64: await pendingTxSaltBase64(
        network: context.network,
        accountUuid: context.accountUuid,
      ),
    );
  }

  Future<rust_sync.MigrationStatus> _getStatusForContext(
    _MigrationCredentialContext context,
  ) {
    return getStatus(
      dbPath: context.dbPath,
      network: context.network,
      accountUuid: context.accountUuid,
    );
  }

  Future<void> _reconcileBackgroundCredential({
    required _MigrationCredentialContext context,
    required rust_sync.MigrationStatus status,
  }) async {
    final activeRunId = status.activeRunId;
    if (activeRunId != null) {
      final manifest = await backgroundCredentialStore.read(
        network: context.network,
        accountUuid: context.accountUuid,
      );
      if (manifest == null) {
        _scheduledBackgroundMigrations.remove(_credentialKey(context));
        return;
      }
      await _resolveManifestContext(manifest, context);
      await backgroundCredentialStore.bindExpectedRunId(
        network: context.network,
        accountUuid: context.accountUuid,
        expectedRunId: activeRunId,
      );
      return;
    }

    final credentialKey = _credentialKey(context);
    _scheduledBackgroundMigrations.remove(credentialKey);

    IronwoodMigrationBackgroundCredentialManifest? manifest;
    try {
      manifest = await backgroundCredentialStore.read(
        network: context.network,
        accountUuid: context.accountUuid,
      );
    } on FormatException {
      await backgroundCredentialStore.delete(
        network: context.network,
        accountUuid: context.accountUuid,
      );
      if (_isTerminalCredentialCleanupPhase(status.phase)) {
        await _cancelBackgroundMigrationBestEffort();
      }
      return;
    }
    if (manifest == null) return;

    await backgroundCredentialStore.delete(
      network: context.network,
      accountUuid: context.accountUuid,
    );
    if (manifest.expectedRunId != null ||
        _isTerminalCredentialCleanupPhase(status.phase)) {
      await _cancelBackgroundMigrationBestEffort();
    }
  }

  Future<IronwoodMigrationBackgroundCredentialManifest> _resolveManifestContext(
    IronwoodMigrationBackgroundCredentialManifest manifest,
    _MigrationCredentialContext context,
  ) async {
    if (manifest.network == context.network &&
        manifest.accountUuid == context.accountUuid) {
      if (manifest.dbPath == context.dbPath) return manifest;

      final storedDbName = _fileName(manifest.dbPath);
      final currentDbName = _fileName(context.dbPath);
      if (isIOS() && storedDbName != null && storedDbName == currentDbName) {
        return backgroundCredentialStore.replaceDbPath(
          network: context.network,
          accountUuid: context.accountUuid,
          expectedDbPath: manifest.dbPath,
          dbPath: context.dbPath,
        );
      }
    }

    throw IronwoodMigrationCredentialContextMismatchException();
  }

  Future<_MigrationOutboxRefreshResult> _refreshMigrationOutbox({
    required _MigrationCredentialContext context,
    required _MigrationCredential credential,
    required bool prepare,
    rust_sync.MigrationStatus? statusForStaleBatchDiscard,
  }) async {
    final lightwalletdUrl = context.lightwalletdUrl;
    if (lightwalletdUrl == null) {
      return const _MigrationOutboxRefreshResult();
    }

    if (prepare) {
      await prepareMigrationOutbox(
        dbPath: context.dbPath,
        lightwalletdUrl: lightwalletdUrl,
        network: context.network,
        accountUuid: context.accountUuid,
        password: credential.password,
        saltBase64: credential.saltBase64,
      );
    }

    final batch = await _stagePersistedMigrationOutbox(
      context: context,
      credential: credential,
      statusForStaleBatchDiscard: statusForStaleBatchDiscard,
    );
    if (batch == null) return const _MigrationOutboxRefreshResult();

    final foregroundRun = await runMigrationOutboxOnceNow();
    final reconciledTxids = (await _reconcileMigrationOutboxReceipts(
      context: context,
    )).reconciledTxids;
    _validateForegroundOutboxRun(
      batch: batch,
      run: foregroundRun,
      reconciledTxids: reconciledTxids,
    );
    return _MigrationOutboxRefreshResult(
      staged: true,
      reconciledReceipt: reconciledTxids.isNotEmpty,
    );
  }

  /// Stages this run's persisted transactions into the native outbox.
  ///
  /// Pass [statusForStaleBatchDiscard] to authorise clearing a stale record: a
  /// native batch that cannot accept the run's scheduled transactions rejects
  /// every staging attempt, and nothing else can remove it. The status decides
  /// whether discarding is safe, so callers without one keep failing closed.
  Future<rust_sync.MigrationOutboxBatch?> _stagePersistedMigrationOutbox({
    required _MigrationCredentialContext context,
    required _MigrationCredential credential,
    String? expectedRunId,
    Set<String> requiredTxids = const {},
    rust_sync.MigrationStatus? statusForStaleBatchDiscard,
  }) async {
    final lightwalletdUrl = context.lightwalletdUrl;
    if (lightwalletdUrl == null) return null;

    final batch = await exportMigrationOutbox(
      dbPath: context.dbPath,
      network: context.network,
      accountUuid: context.accountUuid,
      password: credential.password,
      saltBase64: credential.saltBase64,
    );
    if (batch == null) return null;
    if (expectedRunId != null && batch.runId != expectedRunId) {
      throw StateError(
        'The restored migration outbox batch does not match the active run.',
      );
    }
    final exportedTxids = batch.items
        .map((item) => item.txidHex.toLowerCase())
        .toSet();
    if (!exportedTxids.containsAll(
      await _stillScheduledTxids(context, requiredTxids),
    )) {
      throw StateError(
        'The restored migration outbox batch is missing a scheduled '
        'transaction.',
      );
    }

    final batchId = _migrationOutboxBatchId(context, batch.runId);
    final stagePayload = <String, Object?>{
      'batchId': batchId,
      'network': context.network,
      'accountUuid': context.accountUuid,
      'runId': batch.runId,
      'lightwalletdUrl': lightwalletdUrl,
      'timingMeanBlocks': batch.timingMeanBlocks,
      'timingMaxBlocks': batch.timingMaxBlocks,
      'createdAtMs': DateTime.now().millisecondsSinceEpoch,
      'nextProofHeight': batch.nextProofHeight,
      'items': batch.items
          .map(
            (item) => <String, Object?>{
              'itemId': item.itemId,
              'partIndex': item.partIndex,
              'txidHex': item.txidHex,
              'rawTransaction': Uint8List.fromList(item.rawTransaction),
              'anchorBoundaryHeight': item.anchorBoundaryHeight,
              'scheduledHeight': item.scheduledHeight,
              'scheduleStartHeight': item.scheduleStartHeight,
              'expiryHeight': item.expiryHeight,
              'targetHeight': item.targetHeight,
            },
          )
          .toList(growable: false),
    };
    Map<String, String> expectedDigests;
    try {
      expectedDigests = await stageMigrationOutboxBatch(stagePayload);
    } catch (error) {
      final status = statusForStaleBatchDiscard;
      if (!_isConflictingOutboxBatchError(error) ||
          status == null ||
          !_canDiscardStaleNativeOutboxBatch(status)) {
        rethrow;
      }
      // The stored record cannot accept this run's scheduled transactions and
      // no transaction of the run has reached the network, so it holds no
      // delivery state worth keeping. Discarding only that record leaves the
      // run's background credential and the rest of the account scope intact.
      if (!await discardMigrationOutboxBatch(batchId: batchId)) rethrow;
      expectedDigests = await stageMigrationOutboxBatch(stagePayload);
    }
    final armedAndScheduled = await armMigrationOutboxBatch(
      batchId: batchId,
      expectedDigests: expectedDigests,
    );
    if (!armedAndScheduled) {
      throw StateError('Failed to schedule the Ironwood migration outbox.');
    }
    _scheduledBackgroundMigrations.add(_credentialKey(context));
    return batch;
  }

  void _validateForegroundOutboxRun({
    required rust_sync.MigrationOutboxBatch batch,
    required IronwoodMigrationOutboxRunResult run,
    required Set<String> reconciledTxids,
  }) {
    final observedHeight = run.observedHeight;
    // Parts the network upgrade holds wait like the desktop's do.
    final hadDueItem =
        observedHeight != null &&
        batch.items.any(
          (item) =>
              item.scheduledHeight <= observedHeight &&
              !run.heldForUpgradeTxids.contains(item.txidHex.toLowerCase()),
        );

    switch (run.outcome) {
      case IronwoodMigrationOutboxRunOutcome.accepted:
        final reconciledCurrentBatch = batch.items.any(
          (item) => reconciledTxids.contains(item.txidHex.toLowerCase()),
        );
        if (!reconciledCurrentBatch) {
          throw StateError(
            'Migration broadcast was accepted but not reconciled.',
          );
        }
        return;
      case IronwoodMigrationOutboxRunOutcome.needsUserAction:
        throw StateError('Migration broadcast needs user action.');
      case IronwoodMigrationOutboxRunOutcome.temporarilyUnavailable:
        throw StateError('Migration broadcast is temporarily unavailable.');
      case IronwoodMigrationOutboxRunOutcome.cancelled:
        throw StateError('Migration broadcast was cancelled.');
      case IronwoodMigrationOutboxRunOutcome.noWork:
        if (hadDueItem) {
          throw StateError(
            'Migration broadcast did not submit a due transfer.',
          );
        }
        return;
      case IronwoodMigrationOutboxRunOutcome.waiting:
        if (hadDueItem) {
          throw StateError('Migration broadcast is waiting to retry.');
        }
        return;
    }
  }

  /// Applies the native outbox's delivery receipts to the wallet DB.
  ///
  /// Returns the transactions it reconciled and how many receipts it could not
  /// apply. An unapplied receipt means delivery already happened but the DB
  /// does not know yet, which reads exactly like "never delivered" downstream —
  /// callers that diagnose a stuck run need to tell those apart.
  Future<({Set<String> reconciledTxids, int unreconciledCount})>
  _reconcileMigrationOutboxReceipts({
    required _MigrationCredentialContext context,
  }) async {
    final rawReceipts = await listMigrationOutboxReceipts();
    final acknowledgedReceiptIds = <String>[];
    final reconciledTxids = <String>{};
    var failedReceiptCount = 0;

    for (final rawReceipt in rawReceipts) {
      if (rawReceipt['network'] != context.network ||
          rawReceipt['accountUuid'] != context.accountUuid) {
        continue;
      }
      try {
        final receipt = _MigrationOutboxReceipt.fromMap(rawReceipt);
        await reconcileMigrationOutboxReceipt(
          dbPath: context.dbPath,
          network: context.network,
          accountUuid: context.accountUuid,
          runId: receipt.runId,
          txidHex: receipt.txidHex,
          outcome: receipt.outcome,
          remoteHeight: receipt.remoteHeight,
          responseMessage: receipt.responseMessage,
          scheduleUpdates: receipt.scheduleUpdates,
          acceptedRawTransaction: receipt.acceptedRawTransaction,
        );
        acknowledgedReceiptIds.add(receipt.receiptId);
        reconciledTxids.add(receipt.txidHex.toLowerCase());
      } catch (error) {
        failedReceiptCount++;
        debugPrint(
          'Failed to reconcile an Ironwood migration outbox receipt: $error',
        );
      }
    }

    if (acknowledgedReceiptIds.isNotEmpty) {
      await acknowledgeMigrationOutboxReceipts(acknowledgedReceiptIds);
    }
    if (failedReceiptCount > 0) {
      debugPrint(
        'Skipped $failedReceiptCount unreconciled Ironwood migration '
        'outbox receipt(s).',
      );
    }
    return (
      reconciledTxids: reconciledTxids,
      unreconciledCount: failedReceiptCount,
    );
  }

  Future<T> _serializeCredentialState<T>(
    _MigrationCredentialContext context,
    Future<T> Function() operation,
  ) async {
    final credentialKey = _credentialKey(context);
    final previous =
        _credentialOperationTails[credentialKey] ?? Future<void>.value();
    final release = Completer<void>();
    final current = previous.then((_) => release.future);
    _credentialOperationTails[credentialKey] = current;

    await previous;
    try {
      return await operation();
    } finally {
      release.complete();
      if (identical(_credentialOperationTails[credentialKey], current)) {
        _credentialOperationTails.remove(credentialKey);
      }
    }
  }

  String _credentialKey(_MigrationCredentialContext context) =>
      '${context.network}:${context.accountUuid}';

  Future<void> _cancelBackgroundMigrationBestEffort() async {
    try {
      await cancelBackgroundMigration();
    } catch (error) {
      debugPrint('Failed to cancel Ironwood background migration: $error');
    }
  }

  Future<void> _reconcileBackgroundPreparationBestEffort(
    rust_sync.MigrationStatus status,
  ) async {
    if (!_usesNativePreparation || !isMobile()) return;
    if (status.phase != kIronwoodMigrationWaitingDenomConfirmationsPhase) {
      return;
    }
    try {
      final authorization = await _getNotificationAuthorizationStatus();
      if (!authorization.allowsBackgroundMigration) return;
      await startBackgroundPreparation();
    } catch (error) {
      debugPrint(
        'Failed to continue Ironwood migration preparation in background: '
        '$error',
      );
    }
  }

  Future<void> _resumeBoundBackgroundPreparationIfNeeded({
    required _MigrationCredentialContext context,
    required rust_sync.MigrationStatus status,
  }) async {
    if (status.phase != kIronwoodMigrationWaitingDenomConfirmationsPhase ||
        status.activeRunId == null) {
      return;
    }
    final manifest = await backgroundCredentialStore.read(
      network: context.network,
      accountUuid: context.accountUuid,
    );
    if (manifest == null || manifest.expectedRunId != status.activeRunId) {
      return;
    }
    await _resolveManifestContext(manifest, context);
    await _reconcileBackgroundPreparationBestEffort(status);
  }

  Future<void> discardKeystonePrivateMigrationRequest({
    required String accountUuid,
    required String requestId,
  }) => discardHardwareMigrationRequest(
    accountUuid: accountUuid,
    requestId: requestId,
  );

  Future<void> discardHardwareMigrationRequest({
    required String accountUuid,
    required String requestId,
  }) {
    final endpoint = getEndpoint();
    return operationRegistry.run(
      network: endpoint.networkName,
      accountUuid: accountUuid,
      operation: () => discardKeystoneMigrationRequest(requestId: requestId),
    );
  }

  Future<rust_sync.KeystoneMigrationProofStatus> keystoneProofStatus({
    required String requestId,
  }) => hardwareMigrationProofStatus(requestId: requestId);

  Future<rust_sync.KeystoneMigrationProofStatus> hardwareMigrationProofStatus({
    required String requestId,
  }) {
    return getKeystoneProofStatus(requestId: requestId);
  }
}

final ironwoodMigrationServiceProvider = Provider<IronwoodMigrationService>((
  ref,
) {
  return IronwoodMigrationService(
    getWalletDbPath: getWalletDbPath,
    getStatus: rust_sync.getOrchardMigrationStatus,
    getPrivatePlan:
        ({required dbPath, required network, required accountUuid}) =>
            rust_sync.getOrchardMigrationPrivatePlan(
              dbPath: dbPath,
              network: network,
              accountUuid: accountUuid,
              spacePreparationBroadcasts:
                  kAppFormFactor == AppFormFactor.desktop,
            ),
    secureStore: AppSecureStore.instance,
    keyringCoordinator: ref.read(linuxKeyringCoordinatorProvider),
    isRequestCurrent: () => ref.mounted,
    getEndpoint: () => ref.read(rpcEndpointFailoverProvider).current,
    resolveEndpoint: () =>
        ref.read(rpcEndpointFailoverProvider.notifier).ensureReady(),
    getSessionPassword: () => ref
        .read(appSecurityProvider.notifier)
        .requireSessionPasswordForNativeSecretUse(),
    getMnemonicBytesForAccount: (accountUuid) => ref
        .read(accountProvider.notifier)
        .getMnemonicBytesForAccount(accountUuid),
    isHardwareAccount: (accountUuid) {
      final state = ref.read(accountProvider).value;
      for (final account in state?.accounts ?? const <AccountInfo>[]) {
        if (account.uuid == accountUuid) return account.isHardware;
      }
      return false;
    },
  );
});

RpcEndpointConfig _missingEndpoint() {
  throw StateError('Ironwood migration endpoint getter is not configured.');
}

String _missingSessionPassword() {
  throw StateError('Ironwood migration password getter is not configured.');
}

Future<List<int>?> _missingMnemonicBytesForAccount(String accountUuid) {
  throw StateError('Ironwood migration mnemonic getter is not configured.');
}

bool _defaultIsMacOS() => Platform.isMacOS;
bool _defaultIsMobile() => Platform.isIOS || Platform.isAndroid;
bool _defaultIsIOS() => Platform.isIOS;
bool _defaultIsAndroid() => Platform.isAndroid;
bool _defaultSupportsNativeMigrationOutbox() => Platform.isIOS;
bool _alwaysTrue() => true;
bool _defaultIsHardwareAccount(String _) => false;

const _backgroundMigrationChannel = MethodChannel(
  'com.zcash.wallet/background_migration',
);

Future<bool> _defaultScheduleBackgroundMigration() async {
  if (!Platform.isIOS) return false;
  return await _backgroundMigrationChannel.invokeMethod<bool>('schedule') ??
      false;
}

Future<bool> _defaultStartBackgroundPreparation() async {
  if (!Platform.isIOS) return false;
  return await _backgroundMigrationChannel.invokeMethod<bool>(
        'startPreparation',
      ) ??
      false;
}

Future<void> _defaultCancelBackgroundMigration() async {
  if (!Platform.isIOS) return;
  await _backgroundMigrationChannel.invokeMethod<void>('cancel');
}

Future<IronwoodMigrationPreparationRuntimeState>
_defaultGetPreparationRuntimeState({
  required String network,
  required String accountUuid,
  required String runId,
}) async {
  if (!Platform.isIOS) {
    return IronwoodMigrationPreparationRuntimeState.idle;
  }
  final value = await _backgroundMigrationChannel.invokeMethod<String>(
    'getPreparationRuntimeState',
    {'network': network, 'accountUuid': accountUuid, 'runId': runId},
  );
  return IronwoodMigrationPreparationRuntimeState.fromNative(value);
}

/// Reports whether this build can run the iOS preparation tracking task.
///
/// Android is intentionally false: this repository has no Android preparation
/// worker and no Android `background_migration` channel, so nothing observes a
/// run while the app is away. `_usesNativePreparation` already keeps Android out
/// of the runtime-state path for the same reason.
Future<bool> _defaultSupportsBackgroundPreparationTracking() async {
  if (!Platform.isIOS) return false;
  return await _backgroundMigrationChannel.invokeMethod<bool>(
        'supportsPreparationTracking',
      ) ??
      false;
}

Future<bool> _alwaysSupportsPreparationTracking() async => true;

Future<void> _defaultAcknowledgePreparationForegroundContinuation({
  required String network,
  required String accountUuid,
  required String runId,
}) async {
  if (!Platform.isIOS) return;
  await _backgroundMigrationChannel.invokeMethod<bool>(
    'ackPreparationForegroundContinuation',
    {'network': network, 'accountUuid': accountUuid, 'runId': runId},
  );
}

Future<bool> _defaultRequestNotificationAuthorization() async {
  if (!Platform.isIOS) return false;
  final status = await _backgroundMigrationChannel.invokeMethod<String>(
    'requestNotificationAuthorization',
  );
  return IronwoodMigrationNotificationAuthorizationStatus.fromNative(
    status,
  ).allowsBackgroundMigration;
}

Future<IronwoodMigrationNotificationAuthorizationStatus>
_defaultGetNotificationAuthorizationStatus() async {
  if (!Platform.isIOS) {
    return IronwoodMigrationNotificationAuthorizationStatus.denied;
  }
  final status = await _backgroundMigrationChannel.invokeMethod<String>(
    'getNotificationAuthorizationStatus',
  );
  return IronwoodMigrationNotificationAuthorizationStatus.fromNative(status);
}

Future<bool> _defaultOpenNotificationSettings() async {
  if (!Platform.isIOS) return false;
  return await _backgroundMigrationChannel.invokeMethod<bool>(
        'openNotificationSettings',
      ) ??
      false;
}

Future<Map<String, String>> _defaultStageMigrationOutboxBatch(
  Map<String, Object?> payload,
) async {
  final result = await _backgroundMigrationChannel
      .invokeMethod<Map<Object?, Object?>>('stageOutboxBatch', payload);
  if (result == null) return const {};
  return result.map((key, value) => MapEntry(key as String, value as String));
}

Future<bool> _defaultArmMigrationOutboxBatch({
  required String batchId,
  required Map<String, String> expectedDigests,
}) async {
  return await _backgroundMigrationChannel.invokeMethod<bool>(
        'armOutboxBatch',
        {'batchId': batchId, 'expectedDigests': expectedDigests},
      ) ??
      false;
}

Future<bool> _defaultRecoverMigrationOutboxBatch({
  required String batchId,
  required String network,
  required String accountUuid,
  required String runId,
  required String lightwalletdUrl,
  required List<String> expectedTxids,
}) async {
  return await _backgroundMigrationChannel
          .invokeMethod<bool>('recoverOutboxBatch', {
            'batchId': batchId,
            'network': network,
            'accountUuid': accountUuid,
            'runId': runId,
            'lightwalletdUrl': lightwalletdUrl,
            'expectedTxids': expectedTxids,
          }) ??
      false;
}

Future<bool> _defaultDiscardMigrationOutboxBatch({
  required String batchId,
}) async {
  return await _backgroundMigrationChannel.invokeMethod<bool>(
        'discardOutboxBatch',
        {'batchId': batchId},
      ) ??
      false;
}

Future<bool> _defaultHasMigrationOutboxBatch({
  required String batchId,
  required String network,
  required String accountUuid,
  required String runId,
  required List<String> expectedTxids,
  required List<String> requiredTxids,
}) async {
  return await _backgroundMigrationChannel
          .invokeMethod<bool>('hasOutboxBatch', {
            'batchId': batchId,
            'network': network,
            'accountUuid': accountUuid,
            'runId': runId,
            'expectedTxids': expectedTxids,
            'requiredTxids': requiredTxids,
          }) ??
      false;
}

Future<List<Map<Object?, Object?>>>
_defaultListMigrationOutboxReceipts() async {
  final result = await _backgroundMigrationChannel.invokeMethod<List<Object?>>(
    'listOutboxReceipts',
  );
  if (result == null) return const [];
  return result
      .map((receipt) => receipt as Map<Object?, Object?>)
      .toList(growable: false);
}

Future<List<String>> _defaultListMigrationOutboxAttemptedTxids({
  required String network,
  required String accountUuid,
  required String runId,
}) async {
  final result = await _backgroundMigrationChannel.invokeMethod<List<Object?>>(
    'listOutboxAttemptedTxids',
    {'network': network, 'accountUuid': accountUuid, 'runId': runId},
  );
  if (result == null) return const [];
  return result.cast<String>();
}

Future<void> _defaultAcknowledgeMigrationOutboxReceipts(
  List<String> receiptIds,
) async {
  await _backgroundMigrationChannel.invokeMethod<void>('ackOutboxReceipts', {
    'receiptIds': receiptIds,
  });
}

Future<IronwoodMigrationOutboxRunResult>
_defaultRunMigrationOutboxOnceNow() async {
  final result = await _backgroundMigrationChannel
      .invokeMethod<Map<Object?, Object?>>('runOutboxOnceNow');
  if (result == null) {
    throw const IronwoodMigrationOutboxProtocolException(
      'Ironwood migration outbox returned no result.',
    );
  }
  return IronwoodMigrationOutboxRunResult.fromMap(result);
}

Future<bool> _defaultRecordVerifiedProofReadiness({
  required String network,
  required String accountUuid,
  required String runId,
  required int observedHeight,
}) async {
  return await _backgroundMigrationChannel
          .invokeMethod<bool>('recordVerifiedProofReadiness', {
            'network': network,
            'accountUuid': accountUuid,
            'runId': runId,
            'observedHeight': observedHeight,
          }) ??
      false;
}

bool _isTerminalCredentialCleanupPhase(String phase) =>
    phase == 'complete' ||
    phase == 'abandoned' ||
    phase == kIronwoodMigrationStoppedByUpgradePhase;

class _MigrationCredentialContext {
  const _MigrationCredentialContext({
    required this.dbPath,
    required this.network,
    required this.accountUuid,
    this.lightwalletdUrl,
  });

  final String dbPath;
  final String network;
  final String accountUuid;
  final String? lightwalletdUrl;
}

String? _fileName(String path) {
  final segments = Uri.file(
    path,
  ).pathSegments.where((segment) => segment.isNotEmpty);
  return segments.isEmpty ? null : segments.last;
}

class _MigrationCredential {
  const _MigrationCredential({
    required this.password,
    required this.saltBase64,
  });

  final String password;
  final String saltBase64;
}

class _MigrationOutboxRefreshResult {
  const _MigrationOutboxRefreshResult({
    this.staged = false,
    this.reconciledReceipt = false,
  });

  final bool staged;
  final bool reconciledReceipt;
}

class _MigrationOutboxReceipt {
  const _MigrationOutboxReceipt({
    required this.receiptId,
    required this.network,
    required this.accountUuid,
    required this.runId,
    required this.txidHex,
    required this.outcome,
    required this.remoteHeight,
    required this.responseMessage,
    required this.scheduleUpdates,
    required this.acceptedRawTransaction,
  });

  factory _MigrationOutboxReceipt.fromMap(Map<Object?, Object?> values) {
    final rawUpdates = values['scheduleUpdates'];
    if (rawUpdates is! List<Object?>) {
      throw const IronwoodMigrationOutboxProtocolException(
        'Ironwood migration outbox receipt has invalid schedule updates.',
      );
    }
    return _MigrationOutboxReceipt(
      receiptId: _requiredOutboxString(values, 'receiptId'),
      network: _requiredOutboxString(values, 'network'),
      accountUuid: _requiredOutboxString(values, 'accountUuid'),
      runId: _requiredOutboxString(values, 'runId'),
      txidHex: _requiredOutboxString(values, 'txidHex'),
      outcome: _requiredOutboxString(values, 'outcome'),
      remoteHeight: _requiredOutboxInt(values, 'remoteHeight'),
      responseMessage: values['responseMessage'] as String?,
      acceptedRawTransaction: values['rawTransaction'] as Uint8List?,
      scheduleUpdates: rawUpdates
          .map((rawUpdate) {
            if (rawUpdate is! Map<Object?, Object?>) {
              throw const IronwoodMigrationOutboxProtocolException(
                'Ironwood migration outbox receipt has an invalid schedule update.',
              );
            }
            return rust_sync.MigrationOutboxScheduleUpdate(
              itemId: _requiredOutboxString(rawUpdate, 'itemId'),
              scheduledHeight: _requiredOutboxInt(rawUpdate, 'scheduledHeight'),
              scheduleStartHeight: _requiredOutboxInt(
                rawUpdate,
                'scheduleStartHeight',
              ),
            );
          })
          .toList(growable: false),
    );
  }

  final String receiptId;
  final String network;
  final String accountUuid;
  final String runId;
  final String txidHex;
  final String outcome;
  final int remoteHeight;
  final String? responseMessage;
  final List<rust_sync.MigrationOutboxScheduleUpdate> scheduleUpdates;
  final Uint8List? acceptedRawTransaction;
}

String _migrationOutboxBatchId(
  _MigrationCredentialContext context,
  String runId,
) => '${context.network}:${context.accountUuid}:$runId';

String _requiredOutboxString(Map<Object?, Object?> values, String key) {
  final value = values[key];
  if (value is String && value.isNotEmpty) return value;
  throw IronwoodMigrationOutboxProtocolException(
    'Ironwood migration outbox value is invalid: $key.',
  );
}

int _requiredOutboxInt(Map<Object?, Object?> values, String key) {
  final value = values[key];
  if (value is int && value >= 0) return value;
  throw IronwoodMigrationOutboxProtocolException(
    'Ironwood migration outbox value is invalid: $key.',
  );
}
