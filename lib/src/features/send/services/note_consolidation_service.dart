import 'dart:async';
import 'dart:io' show Platform;
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../main.dart' show log;
import '../../../core/l10n/l10n.dart';
import '../../../core/storage/linux_keyring_coordinator.dart';
import '../../../core/storage/linux_secret_operation_guard.dart';
import '../../../core/storage/wallet_paths.dart';
import '../../../providers/account_provider.dart';
import '../../../providers/app_security_provider.dart';
import '../../../providers/pending_activity_evidence_provider.dart';
import '../../../providers/rpc_endpoint_failover_provider.dart';
import '../../../providers/sync_provider.dart';
import '../../../rust/api/sync.dart' as rust_sync;
import '../../../rust/api/wallet.dart' as rust_wallet;
import '../../keystone/services/keystone_qr_config.dart';
import 'send_flow.dart' show discardSendProposal, runSendBroadcast;

export '../../../core/zcash/spendable_wait.dart'
    show kNoteConsolidationConfirmations;

/// Prefix emitted by Rust when a transaction proposal or serialized tx
/// exceeds shielded action or byte limits.
const kTxLimitExceededPrefix = 'TX_LIMIT_EXCEEDED:';

/// Hard upper bound on consolidation batches per run (TigerStyle loop cap).
const kNoteConsolidationMaxBatchesCap = 32;

/// Progress for a single blocked payment. Every submitted batch
/// replaces its inputs with one output, initially excluded by the wallet.
class HardwareConsolidationProgress {
  const HardwareConsolidationProgress({
    required this.targetNotesMax,
    required this.remainingSpendable,
    required this.pendingOutputs,
  });

  final int targetNotesMax;
  final int remainingSpendable;
  final int pendingOutputs;

  int get remainingReduction {
    final remaining = remainingSpendable + pendingOutputs - targetNotesMax;
    return remaining > 0 ? remaining : 0;
  }

  /// A prior output can become spendable while the signer is away. Count it
  /// exactly once. Other changes invalidate the quote and require a new plan.
  int? pendingFor(int spendable) {
    final newlySpendable = spendable - remainingSpendable;
    if (newlySpendable < 0 || newlySpendable > pendingOutputs) return null;
    return pendingOutputs - newlySpendable;
  }
}

/// Parsed fields from a `TX_LIMIT_EXCEEDED:...` error returned by Rust.
class TxLimitExceededInfo {
  const TxLimitExceededInfo({
    required this.actionsRequired,
    required this.actionsMax,
    required this.bytesEstimated,
    required this.bytesMax,
    required this.consolidatable,
    required this.message,
  });

  final int actionsRequired;
  final int actionsMax;
  final int bytesEstimated;
  final int bytesMax;
  final bool consolidatable;
  final String message;

  bool get exceedsActionLimit => actionsRequired > actionsMax;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is TxLimitExceededInfo &&
          runtimeType == other.runtimeType &&
          actionsRequired == other.actionsRequired &&
          actionsMax == other.actionsMax &&
          bytesEstimated == other.bytesEstimated &&
          bytesMax == other.bytesMax &&
          consolidatable == other.consolidatable &&
          message == other.message;

  @override
  int get hashCode => Object.hash(
    actionsRequired,
    actionsMax,
    bytesEstimated,
    bytesMax,
    consolidatable,
    message,
  );

  @override
  String toString() =>
      'TxLimitExceededInfo(actionsRequired: $actionsRequired, ' // l10n-ignore: debug representation
      'actionsMax: $actionsMax, bytesEstimated: $bytesEstimated, '
      'bytesMax: $bytesMax, consolidatable: $consolidatable, '
      'message: $message)';
}

/// Parses a Rust `TX_LIMIT_EXCEEDED:` error string (including FRB-wrapped
/// `AnyhowException(...)` strings) into structured [TxLimitExceededInfo].
///
/// Returns `null` for any error that does not contain a valid, complete
/// `TX_LIMIT_EXCEEDED:` token header.
TxLimitExceededInfo? parseTxLimitExceededError(Object error) {
  final raw = error.toString();
  final prefixIndex = raw.indexOf(kTxLimitExceededPrefix);
  if (prefixIndex < 0) return null;

  final afterPrefix = raw.substring(
    prefixIndex + kTxLimitExceededPrefix.length,
  );
  final splitMatch = RegExp(r'\s+').firstMatch(afterPrefix);
  final tokenBlock = splitMatch == null
      ? afterPrefix
      : afterPrefix.substring(0, splitMatch.start);
  var tail = splitMatch == null
      ? ''
      : afterPrefix.substring(splitMatch.end).trim();

  // Strip FRB AnyhowException(...) trailing wrapper and stack lines if present.
  final firstNewline = tail.indexOf('\n');
  if (firstNewline >= 0) {
    tail = tail.substring(0, firstNewline).trim();
  }
  final wrappedInParens =
      prefixIndex > 0 && raw.substring(0, prefixIndex).contains('(');
  if (wrappedInParens && tail.endsWith(')')) {
    final opens = '('.allMatches(tail).length;
    final closes = ')'.allMatches(tail).length;
    if (closes > opens) {
      tail = tail.substring(0, tail.length - 1).trim();
    }
  }

  final fields = <String, String>{};
  for (final pair in tokenBlock.split(':')) {
    final eqIndex = pair.indexOf('=');
    if (eqIndex <= 0 || eqIndex == pair.length - 1) return null;
    final key = pair.substring(0, eqIndex);
    var value = pair.substring(eqIndex + 1);
    if (wrappedInParens && value.endsWith(')')) {
      value = value.substring(0, value.length - 1);
    }
    fields[key] = value;
  }

  final actionsRequired = int.tryParse(fields['actions_required'] ?? '');
  final actionsMax = int.tryParse(fields['actions_max'] ?? '');
  final bytesEstimated = int.tryParse(fields['bytes_estimated'] ?? '');
  final bytesMax = int.tryParse(fields['bytes_max'] ?? '');
  final consolidatableRaw = fields['consolidatable'];
  final bool? consolidatable = switch (consolidatableRaw) {
    'true' => true,
    'false' => false,
    _ => null,
  };

  if (actionsRequired == null ||
      actionsMax == null ||
      bytesEstimated == null ||
      bytesMax == null ||
      actionsRequired < 0 ||
      actionsMax < 0 ||
      bytesEstimated < 0 ||
      bytesMax < 0 ||
      consolidatable == null) {
    return null;
  }

  return TxLimitExceededInfo(
    actionsRequired: actionsRequired,
    actionsMax: actionsMax,
    bytesEstimated: bytesEstimated,
    bytesMax: bytesMax,
    consolidatable: consolidatable,
    message: tail,
  );
}

/// Returns clean localized user copy for [TxLimitExceededInfo].
///
/// Never exposes raw `TX_LIMIT_EXCEEDED:` tokens.
String friendlyTxLimitExceededMessage(
  AppLocalizations l10n,
  TxLimitExceededInfo info,
) {
  return info.consolidatable
      ? l10n.sendTxLimitExceededConsolidatable
      : l10n.sendTxLimitExceededTooLarge;
}

bool nu9PreparationChanged(Object error) =>
    error.toString().toLowerCase().contains('nu9 preparation plan changed');

/// Formats an arbitrary error emitted during consolidation into clean
/// localized user copy.
String friendlyConsolidationError(AppLocalizations l10n, Object error) {
  final txLimit = parseTxLimitExceededError(error);
  if (txLimit != null) {
    return friendlyTxLimitExceededMessage(l10n, txLimit);
  }
  final lower = error.toString().toLowerCase();
  if (nu9PreparationChanged(error)) {
    return l10n.sendConsolidateNu9Changed;
  }
  if (lower.contains('wallet sync is still finishing') ||
      lower.contains('wallet sync failed') ||
      lower.contains('wallet must sync')) {
    return l10n.sendErrorSyncFinishing;
  }
  if (lower.contains('grpc connect failed') ||
      lower.contains('connection refused') ||
      lower.contains('dns error') ||
      lower.contains('tls error') ||
      lower.contains('timed out')) {
    return l10n.sendErrorNetwork;
  }
  if (lower.contains('mnemonic not found')) {
    return l10n.sendConsolidateErrorKeysUnavailable;
  }
  if (lower.contains('no eligible') ||
      lower.contains('nothing to consolidate') ||
      lower.contains('dust')) {
    return l10n.sendConsolidateErrorNoEligibleNotes;
  }
  if (lower.contains('round not found') ||
      lower.contains('signing request expired before broadcast')) {
    return l10n.sendConsolidateErrorKeystoneExpired;
  }
  if (lower.contains('signature') ||
      lower.contains('cbor') ||
      lower.contains('zcash-batch-sig-result')) {
    return l10n.sendConsolidateErrorKeystoneSignature;
  }
  return l10n.sendConsolidateErrorGeneric;
}

/// Cooperative cancellation token checked between consolidation batches.
class NoteConsolidationCancelToken {
  var _cancelled = false;

  bool get isCancelled => _cancelled;

  void cancel() {
    _cancelled = true;
  }
}

enum NoteConsolidationPhase {
  idle,
  loadingStatus,
  ready,
  consolidating,
  completed,
  capReached,
  stopped,
  failed,
}

class NoteConsolidationProgress {
  const NoteConsolidationProgress({
    required this.phase,
    required this.completedBatches,
    required this.totalBatches,
    required this.inputsConsolidated,
    this.txids = const <String>[],
    this.errorMessage,
    this.hasPendingBroadcast = false,
    this.stoppedEarly = false,
    this.capReached = false,
  });

  final NoteConsolidationPhase phase;
  final int completedBatches;
  final int totalBatches;
  final int inputsConsolidated;
  final List<String> txids;
  final String? errorMessage;
  final bool hasPendingBroadcast;
  final bool stoppedEarly;
  final bool capReached;
}

class NoteConsolidationRunResult {
  const NoteConsolidationRunResult({
    required this.completedBatches,
    required this.totalBatches,
    required this.inputsConsolidated,
    required this.txids,
    this.stoppedEarly = false,
    this.capReached = false,
    this.hasPendingBroadcast = false,
    this.errorMessage,
  });

  final int completedBatches;
  final int totalBatches;
  final int inputsConsolidated;
  final List<String> txids;
  final bool stoppedEarly;
  final bool capReached;
  final bool hasPendingBroadcast;
  final String? errorMessage;

  bool get succeeded => errorMessage == null;
}

typedef Nu9PreparationQuote = rust_sync.Nu9PreparationQuote;
typedef Nu9PreparationLoader =
    Future<Nu9PreparationQuote?> Function({required String accountUuid});

typedef NoteConsolidationStatusLoader =
    Future<rust_sync.NoteConsolidationStatus> Function({
      required String accountUuid,
      int? requiredActionReduction,
    });

typedef NoteConsolidationBatchProposer =
    Future<rust_sync.ConsolidationBatchProposalResult> Function({
      required String accountUuid,
      required String sendFlowId,
      int priorPendingOutputsCount,
      int? targetNotesMax,
      List<String>? nu9Approval,
    });

typedef NoteConsolidationSoftwareBatchExecutor =
    Future<rust_sync.ConsolidationBatchResult> Function({
      required String accountUuid,
      int priorPendingOutputsCount,
      int? targetNotesMax,
      List<String>? nu9Approval,
    });

typedef NoteConsolidationAddressLoader =
    Future<String> Function({required String accountUuid});

typedef NoteConsolidationAfterSendRefresh = Future<void> Function();

typedef NoteConsolidationProposalDiscarder =
    Future<void> Function({
      required BigInt proposalId,
      required String sendFlowId,
      required String accountUuid,
      required String logContext,
    });

typedef NoteConsolidationKeystoneRoundPreparer =
    Future<rust_sync.KeystoneConsolidationRoundResult> Function({
      required String accountUuid,
      int priorPendingOutputsCount,
      int? targetNotesMax,
      List<String>? nu9Approval,
    });

typedef NoteConsolidationKeystoneRoundProver =
    Future<void> Function({required String requestId});

typedef NoteConsolidationKeystoneRoundCompleter =
    Future<rust_sync.KeystoneConsolidationCompleteResult> Function({
      required String accountUuid,
      required String requestId,
      required List<int> responseCbor,
    });

typedef NoteConsolidationKeystoneRoundDiscarder =
    Future<void> Function({
      required String accountUuid,
      required String requestId,
    });

final consolidationBroadcastProvider = Provider((ref) => runSendBroadcast);

final noteConsolidationServiceProvider = Provider<NoteConsolidationService>((
  ref,
) {
  return NoteConsolidationService.fromRef(ref);
});

/// Orchestrates note consolidation status inspection, software batch execution,
/// and single-batch proposal preparation for hardware signing.
class NoteConsolidationService {
  NoteConsolidationService({
    required NoteConsolidationStatusLoader loadStatus,
    Nu9PreparationLoader? loadNu9Preparation,
    required NoteConsolidationBatchProposer proposeBatch,
    required NoteConsolidationSoftwareBatchExecutor executeSoftwareBatch,
    required NoteConsolidationAddressLoader loadOwnUnifiedAddress,
    required NoteConsolidationAfterSendRefresh refreshAfterSend,
    NoteConsolidationProposalDiscarder? discardProposal,
    NoteConsolidationKeystoneRoundPreparer? prepareKeystoneRound,
    NoteConsolidationKeystoneRoundProver? proveKeystoneRound,
    NoteConsolidationKeystoneRoundCompleter? completeKeystoneRound,
    NoteConsolidationKeystoneRoundDiscarder? discardKeystoneRound,
  }) : _loadStatus = loadStatus,
       _loadNu9Preparation = loadNu9Preparation,
       _proposeBatch = proposeBatch,
       _executeSoftwareBatch = executeSoftwareBatch,
       _loadOwnUnifiedAddress = loadOwnUnifiedAddress,
       _refreshAfterSend = refreshAfterSend,
       _discardProposal = discardProposal,
       _prepareKeystoneRound = prepareKeystoneRound,
       _proveKeystoneRound = proveKeystoneRound,
       _completeKeystoneRound = completeKeystoneRound,
       _discardKeystoneRound = discardKeystoneRound;

  factory NoteConsolidationService.fromRef(Ref ref) {
    // A round can finish preparing after its dialog has been disposed.
    final sync = ref.watch(syncProvider.notifier);

    void ensureActiveKeystoneAccount(String accountUuid) {
      final active = ref.read(accountProvider).asData?.value.activeAccount;
      if (!ref.read(appSecurityProvider).isUnlocked ||
          active == null ||
          active.uuid != accountUuid ||
          !active.isKeystone) {
        throw StateError('Keystone consolidation account changed');
      }
    }

    void ensurePreparationAccount(String uuid, {bool? hardware}) {
      final active = ref.read(accountProvider).asData?.value.activeAccount;
      if (!ref.read(appSecurityProvider).isUnlocked ||
          active == null ||
          active.uuid != uuid ||
          active.hardwareSignerKind == HardwareSignerKind.unavailable ||
          (hardware != null && active.isHardware != hardware)) {
        throw StateError('NU9 preparation plan changed');
      }
    }

    return NoteConsolidationService(
      loadNu9Preparation: ({required String accountUuid}) async {
        // Home already requires a fully scanned tip. Never trigger a sync or
        // endpoint request based on the number of notes in the account.
        final dbPath = await getWalletDbPath();
        ensurePreparationAccount(accountUuid);
        final network = ref
            .read(rpcEndpointFailoverProvider)
            .current
            .networkName;
        final quote = await rust_sync.getNu9PreparationStatus(
          dbPath: dbPath,
          network: network,
          accountUuid: accountUuid,
        );
        ensurePreparationAccount(accountUuid);
        if (ref.read(rpcEndpointFailoverProvider).current.networkName !=
            network) {
          return null;
        }
        return quote;
      },
      loadStatus:
          ({required String accountUuid, int? requiredActionReduction}) {
            return ref
                .read(syncProvider.notifier)
                .runWithAuthoritativeSpendable(
                  accountUuid: accountUuid,
                  operation: () async {
                    final dbPath = await getWalletDbPath();
                    final endpoint = ref
                        .read(rpcEndpointFailoverProvider)
                        .current;
                    return rust_sync.getNoteConsolidationStatus(
                      dbPath: dbPath,
                      network: endpoint.networkName,
                      accountUuid: accountUuid,
                      requiredActionReduction: requiredActionReduction,
                    );
                  },
                );
          },
      proposeBatch:
          ({
            required String accountUuid,
            required String sendFlowId,
            int priorPendingOutputsCount = 0,
            int? targetNotesMax,
            List<String>? nu9Approval,
          }) {
            return ref
                .read(syncProvider.notifier)
                .runWithAuthoritativeSpendable(
                  accountUuid: accountUuid,
                  operation: () async {
                    final dbPath = await getWalletDbPath();
                    final endpoint = ref
                        .read(rpcEndpointFailoverProvider)
                        .current;
                    if (nu9Approval != null) {
                      ensurePreparationAccount(accountUuid, hardware: true);
                    }
                    return rust_sync.proposeConsolidationBatch(
                      lightwalletdUrl: nu9Approval == null
                          ? null
                          : endpoint.normalizedLightwalletdUrl,
                      dbPath: dbPath,
                      network: endpoint.networkName,
                      accountUuid: accountUuid,
                      sendFlowId: sendFlowId,
                      priorPendingOutputsCount: priorPendingOutputsCount,
                      targetNotesMax: targetNotesMax,
                      nu9Approval: nu9Approval,
                    );
                  },
                );
          },
      executeSoftwareBatch:
          ({
            required String accountUuid,
            int priorPendingOutputsCount = 0,
            int? targetNotesMax,
            List<String>? nu9Approval,
          }) {
            return ref
                .read(syncProvider.notifier)
                .runWithAuthoritativeSpendable(
                  accountUuid: accountUuid,
                  operation: () async {
                    final secretGuard = LinuxSecretOperationGuard(
                      store: ref.read(linuxSecretOperationStoreProvider),
                      coordinator: ref.read(linuxKeyringCoordinatorProvider),
                      isRequestCurrent: () => ref.mounted,
                      readAccounts: () => ref.read(accountProvider).value,
                      accountUuid: accountUuid,
                    );
                    final dbPath = await getWalletDbPath();
                    secretGuard.check();
                    final endpoint = ref
                        .read(rpcEndpointFailoverProvider)
                        .current;

                    if (nu9Approval != null) {
                      ensurePreparationAccount(accountUuid, hardware: false);
                    }
                    final observeBroadcast = ref
                        .read(pendingActivityEvidenceProvider.notifier)
                        .broadcastObserver(accountUuid);
                    final uncertain = ref
                        .read(pendingActivityEvidenceProvider.notifier)
                        .uncertainSubmissionObserver(accountUuid);
                    late final rust_sync.ConsolidationBatchResult result;
                    if (Platform.isMacOS && !secretGuard.enabled) {
                      final password = ref
                          .read(appSecurityProvider.notifier)
                          .requireSessionPasswordForNativeSecretUse();
                      result = await rust_sync
                          .executeConsolidationBatchWithMacosStoredMnemonic(
                            dbPath: dbPath,
                            lightwalletdUrl: endpoint.normalizedLightwalletdUrl,
                            network: endpoint.networkName,
                            accountUuid: accountUuid,
                            password: password,
                            priorPendingOutputsCount: priorPendingOutputsCount,
                            targetNotesMax: targetNotesMax,
                            nu9Approval: nu9Approval,
                          );
                    } else {
                      final Uint8List? mnemonicBytes = await ref
                          .read(accountProvider.notifier)
                          .getMnemonicBytesForAccount(accountUuid);
                      late final Future<rust_sync.ConsolidationBatchResult>
                      resultFuture;
                      try {
                        if (secretGuard.enabled) {
                          secretGuard.check();
                        }
                        if (mnemonicBytes == null || mnemonicBytes.isEmpty) {
                          throw StateError(
                            'Mnemonic not found for the active account.',
                          );
                        }
                        if (nu9Approval != null) {
                          ensurePreparationAccount(
                            accountUuid,
                            hardware: false,
                          );
                        }
                        resultFuture = rust_sync.executeConsolidationBatch(
                          dbPath: dbPath,
                          lightwalletdUrl: endpoint.normalizedLightwalletdUrl,
                          network: endpoint.networkName,
                          accountUuid: accountUuid,
                          mnemonicBytes: mnemonicBytes,
                          priorPendingOutputsCount: priorPendingOutputsCount,
                          targetNotesMax: targetNotesMax,
                          nu9Approval: nu9Approval,
                        );
                      } finally {
                        mnemonicBytes?.fillRange(0, mnemonicBytes.length, 0);
                      }
                      result = await resultFuture;
                    }

                    if (!ref.mounted ||
                        ref.read(appSecurityProvider).requiresUnlock) {
                      return result;
                    }
                    if (result.status == 'broadcast_unknown' &&
                        result.broadcastFailureKind != 'rejected') {
                      uncertain(result.txid);
                    }
                    if (result.status == 'broadcasted') {
                      observeBroadcast(result.txid);
                    } else if (result.broadcastFailureKind != 'rejected' &&
                        result.message != null) {
                      final switched = await ref
                          .read(rpcEndpointFailoverProvider.notifier)
                          .switchToFallbackFor(
                            result.message!,
                            endpoint: endpoint,
                            operation:
                                'note consolidation broadcast', // l10n-ignore: diagnostic operation label
                          );
                      if (switched) {
                        unawaited(
                          ref.read(syncProvider.notifier).restartSync(),
                        );
                      }
                    }
                    return result;
                  },
                );
          },
      loadOwnUnifiedAddress: ({required String accountUuid}) async {
        final dbPath = await getWalletDbPath();
        final endpoint = ref.read(rpcEndpointFailoverProvider).current;
        return rust_wallet.getUnifiedAddress(
          dbPath: dbPath,
          network: endpoint.networkName,
          accountUuid: accountUuid,
        );
      },
      refreshAfterSend: () async {
        try {
          await ref.read(syncProvider.notifier).refreshAfterSend();
        } catch (e) {
          log('NoteConsolidation: refreshAfterSend failed (non-critical): $e');
        }
      },
      prepareKeystoneRound:
          ({
            required String accountUuid,
            int priorPendingOutputsCount = 0,
            int? targetNotesMax,
            List<String>? nu9Approval,
          }) {
            return ref
                .read(syncProvider.notifier)
                .runWithAuthoritativeSpendable(
                  accountUuid: accountUuid,
                  operation: () async {
                    final dbPath = await getWalletDbPath();
                    final endpoint = ref
                        .read(rpcEndpointFailoverProvider)
                        .current;
                    ensureActiveKeystoneAccount(accountUuid);
                    if (nu9Approval != null) {
                      ensurePreparationAccount(accountUuid, hardware: true);
                    }
                    return rust_sync.prepareKeystoneConsolidationRound(
                      dbPath: dbPath,
                      lightwalletdUrl: endpoint.normalizedLightwalletdUrl,
                      network: endpoint.networkName,
                      accountUuid: accountUuid,
                      priorPendingOutputsCount: priorPendingOutputsCount,
                      targetNotesMax: targetNotesMax,
                      nu9Approval: nu9Approval,
                      maxFragmentLen: BigInt.from(keystoneQrFragmentLength),
                    );
                  },
                );
          },
      proveKeystoneRound: ({required String requestId}) =>
          rust_sync.proveKeystoneConsolidationRound(requestId: requestId),
      completeKeystoneRound:
          ({
            required String accountUuid,
            required String requestId,
            required List<int> responseCbor,
          }) async {
            final dbPath = await getWalletDbPath();
            final endpoint = ref.read(rpcEndpointFailoverProvider).current;
            ensureActiveKeystoneAccount(accountUuid);
            final evidence = ref.read(pendingActivityEvidenceProvider.notifier);
            final uncertain = evidence.uncertainSubmissionObserver(accountUuid);
            final observed = evidence.broadcastObserver(accountUuid);
            final result = await rust_sync.completeKeystoneConsolidationRound(
              dbPath: dbPath,
              lightwalletdUrl: endpoint.normalizedLightwalletdUrl,
              network: endpoint.networkName,
              accountUuid: accountUuid,
              requestId: requestId,
              responseCbor: responseCbor,
            );
            // Rust returns an acknowledged prefix followed by at most one
            // ambiguous transaction. Never attribute it to the whole round.
            for (final id in result.txids.take(result.broadcastedCount)) {
              observed(id);
            }
            if (result.status == 'broadcast_unknown' &&
                result.txids.length == result.broadcastedCount + 1) {
              uncertain(result.txids.last);
            }
            if (result.status != 'broadcasted' &&
                result.status != 'broadcasted_storage_failed' &&
                result.status != 'partial_storage_failed' &&
                result.broadcastFailureKind != 'rejected' &&
                result.message != null) {
              try {
                final switched = await ref
                    .read(rpcEndpointFailoverProvider.notifier)
                    .switchToFallbackFor(
                      result.message!,
                      endpoint: endpoint,
                      operation:
                          'keystone note consolidation broadcast', // l10n-ignore: diagnostic operation label
                    );
                if (switched) {
                  unawaited(ref.read(syncProvider.notifier).restartSync());
                }
              } catch (error) {
                // A failover error cannot change the outcome of a submitted round.
                log(
                  'NoteConsolidation: Keystone endpoint failover failed: $error',
                );
              }
            }
            return result;
          },
      discardKeystoneRound: ({required accountUuid, required requestId}) async {
        await rust_sync.discardKeystoneConsolidationRound(requestId: requestId);
        await sync.refreshAfterProposalRelease(accountUuid);
      },
    );
  }

  final Nu9PreparationLoader? _loadNu9Preparation;
  final NoteConsolidationStatusLoader _loadStatus;

  Future<Nu9PreparationQuote?> loadNu9Preparation({
    required String accountUuid,
  }) async => _loadNu9Preparation?.call(accountUuid: accountUuid);

  final NoteConsolidationBatchProposer _proposeBatch;
  final NoteConsolidationSoftwareBatchExecutor _executeSoftwareBatch;
  final NoteConsolidationAddressLoader _loadOwnUnifiedAddress;
  final NoteConsolidationAfterSendRefresh _refreshAfterSend;
  final NoteConsolidationProposalDiscarder? _discardProposal;
  final NoteConsolidationKeystoneRoundPreparer? _prepareKeystoneRound;
  final NoteConsolidationKeystoneRoundProver? _proveKeystoneRound;
  final NoteConsolidationKeystoneRoundCompleter? _completeKeystoneRound;
  final NoteConsolidationKeystoneRoundDiscarder? _discardKeystoneRound;

  bool get hasCustomProposalDiscarder => _discardProposal != null;

  Future<rust_sync.KeystoneConsolidationRoundResult> prepareKeystoneRound({
    required String accountUuid,
    int priorPendingOutputsCount = 0,
    int? targetNotesMax,
    List<String>? nu9Approval,
  }) {
    final prepare = _prepareKeystoneRound;
    if (prepare == null) {
      throw UnimplementedError('prepareKeystoneRound is not configured.');
    }
    return prepare(
      accountUuid: accountUuid,
      priorPendingOutputsCount: priorPendingOutputsCount,
      targetNotesMax: targetNotesMax,
      nu9Approval: nu9Approval,
    );
  }

  Future<void> proveKeystoneRound({required String requestId}) {
    final prove = _proveKeystoneRound;
    if (prove == null) {
      throw UnimplementedError('proveKeystoneRound is not configured.');
    }
    return prove(requestId: requestId);
  }

  Future<rust_sync.KeystoneConsolidationCompleteResult> completeKeystoneRound({
    required String accountUuid,
    required String requestId,
    required List<int> responseCbor,
  }) async {
    final complete = _completeKeystoneRound;
    if (complete == null) {
      throw UnimplementedError('completeKeystoneRound is not configured.');
    }
    final result = await complete(
      accountUuid: accountUuid,
      requestId: requestId,
      responseCbor: responseCbor,
    );
    if (result.broadcastedCount > 0 || result.txids.isNotEmpty) {
      await _refreshAfterSend();
    }
    return result;
  }

  Future<bool> discardKeystoneRound({
    required String accountUuid,
    required String requestId,
  }) async {
    if (requestId.trim().isEmpty) return true;
    final discard = _discardKeystoneRound;
    if (discard == null) return false;
    try {
      await discard(accountUuid: accountUuid, requestId: requestId);
      return true;
    } catch (e) {
      log('NoteConsolidation: discardKeystoneRound failed: $e');
      return false;
    }
  }

  Future<rust_sync.NoteConsolidationStatus> loadStatus({
    required String accountUuid,
    int? requiredActionReduction,
  }) => _loadStatus(
    accountUuid: accountUuid,
    requiredActionReduction: requiredActionReduction,
  );

  Future<rust_sync.ConsolidationBatchProposalResult> proposeBatch({
    required String accountUuid,
    required String sendFlowId,
    int priorPendingOutputsCount = 0,
    int? targetNotesMax,
    List<String>? nu9Approval,
  }) => _proposeBatch(
    accountUuid: accountUuid,
    sendFlowId: sendFlowId,
    priorPendingOutputsCount: priorPendingOutputsCount,
    targetNotesMax: targetNotesMax,
    nu9Approval: nu9Approval,
  );

  Future<String> loadOwnUnifiedAddress({required String accountUuid}) =>
      _loadOwnUnifiedAddress(accountUuid: accountUuid);

  Future<bool> discardProposal({
    required BigInt proposalId,
    required String sendFlowId,
    required String accountUuid,
    required String logContext,
    SyncNotifier? syncNotifier,
  }) async {
    final custom = _discardProposal;
    if (custom != null) {
      await custom(
        proposalId: proposalId,
        sendFlowId: sendFlowId,
        accountUuid: accountUuid,
        logContext: logContext,
      );
      return true;
    }
    if (syncNotifier == null) {
      throw StateError(
        'SyncNotifier must be captured before awaiting when discarding a '
        'consolidation proposal.',
      );
    }
    return discardSendProposal(
      proposalId: proposalId,
      sendFlowId: sendFlowId,
      logContext: logContext,
      syncNotifier: syncNotifier,
      accountUuid: accountUuid,
    );
  }

  /// Runs software note consolidation one batch transaction at a time up to a
  /// bounded iteration cap.
  ///
  /// Cancellation via [cancelToken] stops cleanly between batches without
  /// rolling back already-broadcast valid transactions. Any non-broadcasted
  /// batch stops the loop immediately so deterministic rejections surface as
  /// errors and uncertain broadcasts do not stack further transactions.
  Future<NoteConsolidationRunResult> runSoftwareConsolidation({
    required AppLocalizations l10n,
    required String accountUuid,
    rust_sync.NoteConsolidationStatus? initialStatus,
    List<String>? nu9Approval,
    int? requiredActionReduction,
    int? maxBatches,
    NoteConsolidationCancelToken? cancelToken,
    void Function(NoteConsolidationProgress progress)? onProgress,
  }) async {
    final status =
        initialStatus ??
        await _loadStatus(
          accountUuid: accountUuid,
          requiredActionReduction: requiredActionReduction,
        );
    if (!status.canConsolidate || status.batchesNeededCount <= 0) {
      const done = NoteConsolidationProgress(
        phase: NoteConsolidationPhase.completed,
        completedBatches: 0,
        totalBatches: 0,
        inputsConsolidated: 0,
      );
      onProgress?.call(done);
      return const NoteConsolidationRunResult(
        completedBatches: 0,
        totalBatches: 0,
        inputsConsolidated: 0,
        txids: <String>[],
      );
    }

    final requestedCap =
        nu9Approval?.length ?? maxBatches ?? status.batchesNeededCount;
    final batchCap = requestedCap.clamp(1, kNoteConsolidationMaxBatchesCap);
    var completed = 0;
    var inputsConsolidated = 0;
    var stoppedEarly = false;
    var hasPendingBroadcast = false;
    var lastNeedsMoreBatches = false;
    final txids = <String>[];

    for (var i = 0; i < batchCap; i++) {
      if (cancelToken?.isCancelled ?? false) {
        stoppedEarly = true;
        break;
      }

      onProgress?.call(
        NoteConsolidationProgress(
          phase: NoteConsolidationPhase.consolidating,
          completedBatches: completed,
          totalBatches: batchCap,
          inputsConsolidated: inputsConsolidated,
          txids: List<String>.unmodifiable(txids),
          hasPendingBroadcast: hasPendingBroadcast,
        ),
      );

      try {
        final result = await _executeSoftwareBatch(
          accountUuid: accountUuid,
          priorPendingOutputsCount: completed,
          nu9Approval: nu9Approval?.sublist(completed),
          targetNotesMax: status.targetNotesMax,
        );
        if (result.inputsConsolidatedCount <= 0) {
          lastNeedsMoreBatches = false;
          break;
        }

        if (result.status != 'broadcasted') {
          // Like Send, a stored TX survives a server rejection. Sync may
          // resubmit it, so keep its ID and stop before the next batch.
          completed += 1;
          inputsConsolidated += result.inputsConsolidatedCount;
          final trimmedTxid = result.txid.trim();
          if (trimmedTxid.isNotEmpty) {
            txids.add(trimmedTxid);
          }
          hasPendingBroadcast = true;
          stoppedEarly = true;
          lastNeedsMoreBatches = result.needsMoreBatches;
          break;
        }

        completed += 1;
        inputsConsolidated += result.inputsConsolidatedCount;
        final trimmedTxid = result.txid.trim();
        if (trimmedTxid.isNotEmpty) {
          txids.add(trimmedTxid);
        }
        final needsMoreAfterConfirmation =
            !result.needsMoreBatches &&
            (result.message?.trim().isNotEmpty ?? false);
        lastNeedsMoreBatches =
            result.needsMoreBatches || needsMoreAfterConfirmation;
        if (nu9Approval != null
            ? completed == nu9Approval.length
            : !result.needsMoreBatches) {
          break;
        }
        if (cancelToken?.isCancelled ?? false) {
          stoppedEarly = true;
          break;
        }
      } catch (error) {
        log('NoteConsolidation: batch ${i + 1} failed: $error');
        if (completed > 0) {
          await _refreshAfterSend();
        }
        final friendly = friendlyConsolidationError(l10n, error);
        onProgress?.call(
          NoteConsolidationProgress(
            phase: NoteConsolidationPhase.failed,
            completedBatches: completed,
            totalBatches: batchCap,
            inputsConsolidated: inputsConsolidated,
            txids: List<String>.unmodifiable(txids),
            errorMessage: friendly,
            hasPendingBroadcast: hasPendingBroadcast,
          ),
        );
        return NoteConsolidationRunResult(
          completedBatches: completed,
          totalBatches: batchCap,
          inputsConsolidated: inputsConsolidated,
          txids: List<String>.unmodifiable(txids),
          hasPendingBroadcast: hasPendingBroadcast,
          errorMessage: friendly,
        );
      }
    }

    if (completed > 0) {
      await _refreshAfterSend();
    }

    final capReached =
        !stoppedEarly && !hasPendingBroadcast && lastNeedsMoreBatches;
    final finalPhase = stoppedEarly
        ? NoteConsolidationPhase.stopped
        : capReached
        ? NoteConsolidationPhase.capReached
        : NoteConsolidationPhase.completed;
    onProgress?.call(
      NoteConsolidationProgress(
        phase: finalPhase,
        completedBatches: completed,
        totalBatches: batchCap,
        inputsConsolidated: inputsConsolidated,
        txids: List<String>.unmodifiable(txids),
        hasPendingBroadcast: hasPendingBroadcast,
        stoppedEarly: stoppedEarly,
        capReached: capReached,
      ),
    );
    return NoteConsolidationRunResult(
      completedBatches: completed,
      totalBatches: batchCap,
      inputsConsolidated: inputsConsolidated,
      txids: List<String>.unmodifiable(txids),
      stoppedEarly: stoppedEarly,
      capReached: capReached,
      hasPendingBroadcast: hasPendingBroadcast,
    );
  }
}
