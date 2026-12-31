import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:zcash_wallet/src/features/send/services/note_consolidation_service.dart';
import 'package:zcash_wallet/src/features/send/services/send_flow.dart';
import 'package:zcash_wallet/src/features/swap/providers/swap_failure_policy.dart';
import 'package:zcash_wallet/src/rust/api/sync.dart' as rust_sync;

import '../../support/test_l10n.dart';

rust_sync.NoteConsolidationStatus _status({
  int batchesNeededCount = 3,
  int targetNotesMax = 32,
  bool canConsolidate = true,
}) => rust_sync.NoteConsolidationStatus(
  spendableNoteCount: 80, orchardSpendableNoteCount: 80, ironwoodSpendableNoteCount: 0,
  txActionsCountMax: 32, targetNotesMax: targetNotesMax, maxInputsPerBatch: 16,
  batchesNeededCount: batchesNeededCount, notesToConsolidateCount: 48,
  estimatedTotalFeeZatoshi: BigInt.from(240000), canConsolidate: canConsolidate, poolName: 'orchard',
);

rust_sync.ConsolidationBatchResult _batch(
  String txid, {
  String status = 'broadcasted',
  bool needsMoreBatches = false,
  String? message,
  String? broadcastFailureKind,
}) => rust_sync.ConsolidationBatchResult(
  txid: txid, status: status, inputsConsolidatedCount: 16,
  outputZatoshi: BigInt.from(1000000), feeZatoshi: BigInt.from(80000),
  remainingSpendableNoteCount: 32, needsMoreBatches: needsMoreBatches,
  message: message, broadcastFailureKind: broadcastFailureKind,
);

NoteConsolidationService _service({
  rust_sync.NoteConsolidationStatus? status,
  required NoteConsolidationSoftwareBatchExecutor executeSoftwareBatch,
  Future<void> Function()? refreshAfterSend,
  NoteConsolidationKeystoneRoundPreparer? prepareKeystoneRound,
  NoteConsolidationKeystoneRoundProver? proveKeystoneRound,
  NoteConsolidationKeystoneRoundCompleter? completeKeystoneRound,
  NoteConsolidationKeystoneRoundDiscarder? discardKeystoneRound,
}) => NoteConsolidationService(
  loadStatus: ({required accountUuid, int? requiredActionReduction}) async => status ?? _status(),
  proposeBatch: ({required accountUuid, required sendFlowId, int priorPendingOutputsCount = 0, int? targetNotesMax, nu9Approval}) =>
      throw UnimplementedError(),
  executeSoftwareBatch: executeSoftwareBatch,
  loadOwnUnifiedAddress: ({required accountUuid}) async => 'u1own',
  refreshAfterSend: refreshAfterSend ?? () async {},
  prepareKeystoneRound: prepareKeystoneRound,
  proveKeystoneRound: proveKeystoneRound,
  completeKeystoneRound: completeKeystoneRound,
  discardKeystoneRound: discardKeystoneRound,
);

void main() {
  test('hardware consolidation never requests a negative reduction', () {
    for (final target in [28, 29, 32]) {
      final progress = HardwareConsolidationProgress(
        targetNotesMax: target,
        remainingSpendable: 21,
        pendingOutputs: 8,
      );
      expect(progress.pendingFor(25), 4);
      expect(progress.remainingReduction, target == 28 ? 1 : 0);
    }
  });

  test('expired Keystone signing requests tell the user to start over', () {
    expect(
      friendlyConsolidationError(testL10n, 'Hardware signing request expired before broadcast: txid=abc'),
      testL10n.sendConsolidateErrorKeystoneExpired,
    );
  });

  group('TX_LIMIT_EXCEEDED parsing and copy', () {
    test('parseTxLimitExceededError handles valid, FRB-wrapped, and malformed strings', () {
      final ok = parseTxLimitExceededError(
        'TX_LIMIT_EXCEEDED:actions_required=80:actions_max=32:'
        'bytes_estimated=255300:bytes_max=240000:consolidatable=true '
        'This transaction requires 80 shielded actions.',
      )!;
      expect((ok.actionsRequired, ok.actionsMax, ok.bytesEstimated, ok.bytesMax, ok.consolidatable, ok.exceedsActionLimit),
          (80, 32, 255300, 240000, true, true));
      expect(ok.message, 'This transaction requires 80 shielded actions.');

      final wrapped = parseTxLimitExceededError(
        'AnyhowException(Propose failed: '
        'TX_LIMIT_EXCEEDED:actions_required=66:actions_max=64:'
        'bytes_estimated=211000:bytes_max=240000:consolidatable=false '
        'Too many actions.)\nstack line 1',
      )!;
      expect((wrapped.actionsRequired, wrapped.actionsMax, wrapped.consolidatable, wrapped.message),
          (66, 64, false, 'Too many actions.'));

      for (final bad in [
        'Insufficient balance',
        'TX_LIMIT_EXCEEDED:actions_required=bad:actions_max=32:bytes_estimated=10:bytes_max=240000:consolidatable=true m',
        'TX_LIMIT_EXCEEDED:actions_required=33:actions_max=32',
        'TX_LIMIT_EXCEEDED:actions_required=33:actions_max=32:bytes_estimated=10:bytes_max=240000:consolidatable=maybe m',
      ]) {
        expect(parseTxLimitExceededError(bad), isNull);
      }
    });

    test('friendlyProposeSendError and swapFailureMessage never leak raw TX_LIMIT_EXCEEDED', () {
      const raw = 'TX_LIMIT_EXCEEDED:actions_required=80:actions_max=32:'
          'bytes_estimated=255300:bytes_max=240000:consolidatable=true raw';
      const nonCons = TxLimitExceededInfo(
        actionsRequired: 40, actionsMax: 32, bytesEstimated: 130000, bytesMax: 240000,
        consolidatable: false, message: 'raw',
      );
      const byteOnly = TxLimitExceededInfo(
        actionsRequired: 20, actionsMax: 32, bytesEstimated: 245000, bytesMax: 240000,
        consolidatable: false, message: 'raw',
      );
      const cons = TxLimitExceededInfo(
        actionsRequired: 80, actionsMax: 32, bytesEstimated: 255300, bytesMax: 240000,
        consolidatable: true, message: 'raw',
      );
      expect(
        friendlyTxLimitExceededMessage(testL10n, cons),
        'This payment requires spending more notes at once than one '
        'transaction allows. Consolidate notes first, then try again.',
      );
      expect(friendlyTxLimitExceededMessage(testL10n, nonCons).toLowerCase(), isNot(contains('consolidate')));
      expect(friendlyTxLimitExceededMessage(testL10n, nonCons).toLowerCase(), contains('smaller amount'));
      expect(friendlyTxLimitExceededMessage(testL10n, byteOnly).toLowerCase(), contains('smaller amount'));

      final msgs = [
        friendlyProposeSendError(testL10n, raw, privacyModeEnabled: false),
        friendlyBroadcastError(testL10n, raw),
        paymentRequestCheckIssueFor(raw).text(testL10n),
        swapFailureMessage(
          SwapFailureOperation.sendZecDeposit,
          Exception(raw),
        ).text(testL10n),
      ];
      for (final m in msgs) {
        expect(m, isNot(contains('TX_LIMIT_EXCEEDED')));
        expect(m.toLowerCase(), contains('consolidate notes'));
      }
      expect(msgs[2].endsWith('.'), isFalse);
    });
  });

  group('NoteConsolidationService.runSoftwareConsolidation', () {
    test('runs sequential batches with priorPendingOutputsCount and enforces capReached', () async {
      var batchCall = 0;
      var refreshCalls = 0;
      final seenPrior = <int>[];
      final seenTargets = <int?>[];
      final phases = <NoteConsolidationPhase>[];

      final res = await _service(
        status: _status(batchesNeededCount: 3, targetNotesMax: 29),
        executeSoftwareBatch: ({required accountUuid, priorPendingOutputsCount = 0, targetNotesMax, nu9Approval}) async {
          seenPrior.add(priorPendingOutputsCount);
          seenTargets.add(targetNotesMax);
          return _batch('tx-${++batchCall}', needsMoreBatches: batchCall < 2);
        },
        refreshAfterSend: () async => refreshCalls += 1,
      ).runSoftwareConsolidation(l10n: testL10n, accountUuid: 'acct-1', onProgress: (p) => phases.add(p.phase));
      expect((res.succeeded, res.completedBatches, res.inputsConsolidated, res.capReached), (true, 2, 32, false));
      expect((refreshCalls, phases.last), (1, NoteConsolidationPhase.completed));
      expect(seenPrior, [0, 1]);
      expect(seenTargets, [29, 29]);

      var capCalls = 0;
      final capPhases = <NoteConsolidationPhase>[];
      final capRes = await _service(
        status: _status(batchesNeededCount: 999),
        executeSoftwareBatch: ({required accountUuid, priorPendingOutputsCount = 0, targetNotesMax, nu9Approval}) async =>
            _batch('tx-${++capCalls}', needsMoreBatches: true),
      ).runSoftwareConsolidation(l10n: testL10n, accountUuid: 'acct-1', onProgress: (p) => capPhases.add(p.phase));
      expect((capCalls, capRes.completedBatches, capRes.capReached, capPhases.last),
          (kNoteConsolidationMaxBatchesCap, kNoteConsolidationMaxBatchesCap, true, NoteConsolidationPhase.capReached));
    });

    test('stops cleanly between batches when cancelled mid-loop', () async {
      var batchCalls = 0;
      var refreshCalls = 0;
      final cancelToken = NoteConsolidationCancelToken();
      final firstBatch = Completer<rust_sync.ConsolidationBatchResult>();

      final runFuture = _service(
        executeSoftwareBatch: ({required accountUuid, priorPendingOutputsCount = 0, targetNotesMax, nu9Approval}) =>
            ++batchCalls == 1 ? firstBatch.future : Future.value(_batch('tx-$batchCalls', needsMoreBatches: true)),
        refreshAfterSend: () async => refreshCalls += 1,
      ).runSoftwareConsolidation(l10n: testL10n, accountUuid: 'acct-1', cancelToken: cancelToken);

      await Future<void>.delayed(Duration.zero);
      cancelToken.cancel();
      firstBatch.complete(_batch('tx-1', needsMoreBatches: true));
      final res = await runFuture;
      expect((batchCalls, res.succeeded, res.stoppedEarly, res.completedBatches, refreshCalls), (1, true, true, 1, 1));
    });

    test('retains the signed batch and pauses after rejection or uncertain broadcast', () async {
      var rejCalls = 0;
      final rejPhases = <NoteConsolidationPhase>[];
      final rej = await _service(
        executeSoftwareBatch: ({required accountUuid, priorPendingOutputsCount = 0, targetNotesMax, nu9Approval}) async {
          rejCalls += 1;
          return _batch('tx-rej', status: 'pending_broadcast', broadcastFailureKind: 'rejected',
              message: 'Broadcast rejected: consensus rule violation', needsMoreBatches: true);
        },
      ).runSoftwareConsolidation(l10n: testL10n, accountUuid: 'acct-1', onProgress: (p) => rejPhases.add(p.phase));
      expect((rejCalls, rej.succeeded, rej.completedBatches, rej.hasPendingBroadcast, rejPhases.last),
          (1, true, 1, true, NoteConsolidationPhase.stopped));
      expect(rej.txids, ['tx-rej']);
      expect(rej.errorMessage, isNull);

      var unkCalls = 0;
      final unkPhases = <NoteConsolidationPhase>[];
      final unk = await _service(
        executeSoftwareBatch: ({required accountUuid, priorPendingOutputsCount = 0, targetNotesMax, nu9Approval}) async {
          unkCalls += 1;
          return _batch('tx-unk', status: 'pending_broadcast', broadcastFailureKind: 'unknown',
              message: 'SendTransaction gRPC failed: timed out', needsMoreBatches: true);
        },
      ).runSoftwareConsolidation(l10n: testL10n, accountUuid: 'acct-1', onProgress: (p) => unkPhases.add(p.phase));
      expect((unkCalls, unk.succeeded, unk.completedBatches, unk.hasPendingBroadcast, unk.stoppedEarly, unkPhases.last),
          (1, true, 1, true, true, NoteConsolidationPhase.stopped));
    });

    test('reports partial failure on later batch error and no-ops cleanly on dust', () async {
      var calls = 0;
      var refreshes = 0;
      final partial = await _service(
        executeSoftwareBatch: ({required accountUuid, priorPendingOutputsCount = 0, targetNotesMax, nu9Approval}) async {
          if (++calls == 1) return _batch('tx-1', needsMoreBatches: true);
          throw Exception('grpc connect failed: connection refused');
        },
        refreshAfterSend: () async => refreshes += 1,
      ).runSoftwareConsolidation(l10n: testL10n, accountUuid: 'acct-1');
      expect((partial.succeeded, partial.completedBatches, partial.inputsConsolidated, refreshes), (false, 1, 16, 1));
      expect(partial.errorMessage, 'Network error. Check your connection and try again.');

      var dustCalls = 0;
      var dustRefreshes = 0;
      final dust = await _service(
        status: _status(batchesNeededCount: 0, canConsolidate: false),
        executeSoftwareBatch: ({required accountUuid, priorPendingOutputsCount = 0, targetNotesMax, nu9Approval}) async =>
            _batch('tx-${++dustCalls}'),
        refreshAfterSend: () async => dustRefreshes += 1,
      ).runSoftwareConsolidation(l10n: testL10n, accountUuid: 'acct-1');
      expect((dust.succeeded, dust.completedBatches, dustCalls, dustRefreshes), (true, 0, 0, 0));
    });

    test('Keystone round helpers refresh after broadcast and report discard failures', () async {
      var refreshes = 0;
      final discarded = <String>[];
      final svc = _service(
        executeSoftwareBatch: ({required accountUuid, priorPendingOutputsCount = 0, targetNotesMax, nu9Approval}) =>
            throw UnimplementedError(),
        refreshAfterSend: () async => refreshes += 1,
        completeKeystoneRound: ({required accountUuid, required requestId, required responseCbor}) async =>
            rust_sync.KeystoneConsolidationCompleteResult(
              txids: requestId == 'req-0' ? const [] : const ['tx-1'],
              status: switch (requestId) {
                'req-ok' => 'broadcasted',
                'req-0' => 'pending_broadcast',
                _ => 'broadcast_unknown',
              },
              broadcastedCount: requestId == 'req-ok' ? 1 : 0,
              totalCount: 1,
              inputsConsolidatedCount: requestId == 'req-ok' ? 16 : 0,
              remainingSpendableNoteCount: 10,
              needsMoreRounds: false,
              needsMoreAfterConfirmation: false,
            ),
        discardKeystoneRound: ({required accountUuid, required requestId}) async {
          expect(accountUuid, 'acct-1');
          discarded.add(requestId);
          if (requestId == 'req-throw') throw StateError('cleanup error');
        },
      );

      await svc.completeKeystoneRound(accountUuid: 'acct-1', requestId: 'req-0', responseCbor: const [1]);
      expect(refreshes, 0);
      await svc.completeKeystoneRound(accountUuid: 'acct-1', requestId: 'req-ok', responseCbor: const [1]);
      expect(refreshes, 1);

      await svc.completeKeystoneRound(accountUuid: 'acct-1', requestId: 'req-unknown', responseCbor: const [1]);
      expect(refreshes, 2);

      Future<bool> discard(String id) =>
          svc.discardKeystoneRound(accountUuid: 'acct-1', requestId: id);
      expect(await discard('req-1'), isTrue);
      expect(await discard('req-throw'), isFalse);
      expect(await discard('   '), isTrue);
      expect(discarded, ['req-1', 'req-throw']);
    });
  });
}
