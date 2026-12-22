import 'dart:async';

import 'package:flutter/material.dart'
    show Material, MaterialApp, MaterialType, Scaffold;
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zcash_wallet/src/core/l10n/app_language.dart';
import 'package:zcash_wallet/src/core/theme/app_theme.dart';
import 'package:zcash_wallet/src/features/send/services/note_consolidation_service.dart';
import 'package:zcash_wallet/src/features/send/widgets/consolidate_notes_dialog.dart';
import 'package:zcash_wallet/src/rust/api/sync.dart' as rust_sync;

const _consolidatableLimit = TxLimitExceededInfo(
  actionsRequired: 80, actionsMax: 64, bytesEstimated: 255300, bytesMax: 240000,
  consolidatable: true, message: 'This transaction requires 80 shielded actions.',
);

const _nonConsolidatableLimit = TxLimitExceededInfo(
  actionsRequired: 70, actionsMax: 64, bytesEstimated: 224000, bytesMax: 240000,
  consolidatable: false, message: 'This transaction requires 70 shielded actions.',
);

rust_sync.NoteConsolidationStatus _status({int batchesNeededCount = 2}) =>
    rust_sync.NoteConsolidationStatus(
      spendableNoteCount: 80, orchardSpendableNoteCount: 80, ironwoodSpendableNoteCount: 0,
      txActionsCountMax: 64, targetNotesMax: 64, maxInputsPerBatch: 16,
      batchesNeededCount: batchesNeededCount, notesToConsolidateCount: 32,
      estimatedTotalFeeZatoshi: BigInt.from(160000), canConsolidate: true, poolName: 'orchard',
    );

rust_sync.ConsolidationBatchResult _batch(
  String txid, {
  String status = 'broadcasted',
  bool needsMoreBatches = false,
  String? broadcastFailureKind,
  String? message,
}) => rust_sync.ConsolidationBatchResult(
  txid: txid, status: status, inputsConsolidatedCount: 16,
  outputZatoshi: BigInt.from(1000000), feeZatoshi: BigInt.from(80000),
  remainingSpendableNoteCount: 50, needsMoreBatches: needsMoreBatches,
  broadcastFailureKind: broadcastFailureKind, message: message,
);

rust_sync.ConsolidationBatchProposalResult _proposal(int id) =>
    rust_sync.ConsolidationBatchProposalResult(
      proposalId: BigInt.from(id), poolName: 'ironwood', inputsCount: 16,
      outputZatoshi: BigInt.from(1000000), feeZatoshi: BigInt.from(80000),
      remainingSpendableNoteCount: 40, needsMoreBatches: true,
      needsMoreAfterConfirmation: false,
    );

NoteConsolidationService _service({
  NoteConsolidationStatusLoader? loadStatus,
  NoteConsolidationBatchProposer? proposeBatch,
  NoteConsolidationSoftwareBatchExecutor? executeSoftwareBatch,
  NoteConsolidationAddressLoader? loadOwnUnifiedAddress,
  NoteConsolidationProposalDiscarder? discardProposal,
}) => NoteConsolidationService(
  loadStatus: loadStatus ?? ({required accountUuid, int? requiredActionReduction}) async => _status(),
  proposeBatch: proposeBatch ??
      ({required accountUuid, required sendFlowId, int priorPendingOutputsCount = 0, int? targetNotesMax}) =>
          throw UnimplementedError(),
  executeSoftwareBatch: executeSoftwareBatch ??
      ({required accountUuid, int priorPendingOutputsCount = 0, int? targetNotesMax}) =>
          throw UnimplementedError(),
  loadOwnUnifiedAddress: loadOwnUnifiedAddress ?? ({required accountUuid}) async => 'u1own',
  refreshAfterSend: () async {},
  discardProposal: discardProposal ??
      ({required proposalId, required sendFlowId, required accountUuid, required logContext}) async {},
);

Future<void> _pumpDialog(
  WidgetTester tester, {
  Key? key,
  TxLimitExceededInfo limitInfo = _consolidatableLimit,
  bool isHardware = false,
  required NoteConsolidationService service,
  ConsolidateNotesHardwareBatchHandler? onStartHardwareBatch,
  void Function(ConsolidateNotesModalOutcome)? onClose,
}) => tester.pumpWidget(
  ProviderScope(
    child: AppTheme(
      data: AppThemeData.dark,
      child: MaterialApp(
        localizationsDelegates: appLocalizationsDelegates,
        home: Scaffold(
          body: Center(
            child: Material(
              type: MaterialType.transparency,
              child: ConsolidateNotesDialog(
                key: key,
                accountUuid: isHardware ? 'acct-hw' : 'acct-1',
                limitInfo: limitInfo,
                isHardware: isHardware,
                service: service,
                onStartHardwareBatch: onStartHardwareBatch,
                onClose: onClose ?? (_) {},
              ),
            ),
          ),
        ),
      ),
    ),
  ),
);

void main() {
  group('ConsolidateNotesDialog', () {
    testWidgets('software flow confirms, shows batch progress, and reaches 2-confirmation completion', (tester) async {
      var calls = 0;
      ConsolidateNotesModalOutcome? outcome;
      final batch1 = Completer<rust_sync.ConsolidationBatchResult>();
      final batch2 = Completer<rust_sync.ConsolidationBatchResult>();

      await _pumpDialog(
        tester,
        service: _service(
          executeSoftwareBatch: ({required accountUuid, priorPendingOutputsCount = 0, targetNotesMax}) =>
              (++calls == 1 ? batch1 : batch2).future,
        ),
        onClose: (v) => outcome = v,
      );
      await tester.pumpAndSettle();
      expect(find.text('Consolidate notes first'), findsOneWidget);
      expect(find.text('0.0016 ZEC'), findsOneWidget);
      expect(find.text('Your own wallet'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('consolidate_confirm_button')));
      await tester.pump();
      expect(find.text('Consolidating batch 1 of 2...'), findsOneWidget);

      batch1.complete(_batch('tx-1', needsMoreBatches: true));
      await tester.pump();
      expect(find.text('Consolidating batch 2 of 2...'), findsOneWidget);

      batch2.complete(_batch('tx-2'));
      await tester.pumpAndSettle();
      expect(find.text('Waiting for confirmation'), findsOneWidget);
      expect(
        find.text('Consolidated 32 notes in 2 transactions. Wait for 2 confirmations, then review and send your payment.'),
        findsOneWidget,
      );

      await tester.tap(find.byKey(const ValueKey('consolidate_back_to_send_button')));
      await tester.pump();
      expect(outcome, ConsolidateNotesModalOutcome.completed);
    });

    testWidgets('non-consolidatable limit hides CTA and dispose cancels mid-loop before batch 2', (tester) async {
      var statusCalls = 0;
      ConsolidateNotesModalOutcome? outcome;
      await _pumpDialog(
        tester,
        limitInfo: _nonConsolidatableLimit,
        service: _service(
          loadStatus: ({required accountUuid, int? requiredActionReduction}) async {
            statusCalls += 1;
            return _status();
          },
        ),
        onClose: (v) => outcome = v,
      );
      await tester.pumpAndSettle();
      expect(statusCalls, 0);
      expect(find.text('Payment too large'), findsOneWidget);
      expect(find.textContaining('smaller amount'), findsOneWidget);
      expect(find.text('Consolidate notes'), findsNothing);
      await tester.tap(find.byKey(const ValueKey('consolidate_close_button')));
      await tester.pump();
      expect(outcome, ConsolidateNotesModalOutcome.cancelled);

      final batch1 = Completer<rust_sync.ConsolidationBatchResult>();
      var batchCalls = 0;
      await _pumpDialog(
        tester,
        key: const ValueKey('dispose-dialog'),
        service: _service(
          loadStatus: ({required accountUuid, int? requiredActionReduction}) async => _status(batchesNeededCount: 3),
          executeSoftwareBatch: ({required accountUuid, priorPendingOutputsCount = 0, targetNotesMax}) =>
              ++batchCalls == 1 ? batch1.future : Future.value(_batch('tx-$batchCalls')),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('consolidate_confirm_button')));
      await tester.pump();
      expect(batchCalls, 1);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      batch1.complete(_batch('tx-1', needsMoreBatches: true));
      await tester.pump();
      await tester.pump();
      expect(batchCalls, 1);
    });

    testWidgets('hardware handoff succeeds and early failures guarantee discardProposal', (tester) async {
      ConsolidateNotesModalOutcome? outcome;
      BigInt? handedId;
      await _pumpDialog(
        tester,
        isHardware: true,
        service: _service(
          proposeBatch: ({required accountUuid, required sendFlowId, priorPendingOutputsCount = 0, targetNotesMax}) async =>
              _proposal(42),
        ),
        onStartHardwareBatch: ({
          required proposal, required sendFlowId, required ownUnifiedAddress,
          required targetNotesMax, required priorPendingOutputsCount,
        }) async {
          handedId = proposal.proposalId;
          expect((ownUnifiedAddress, targetNotesMax, priorPendingOutputsCount), ('u1own', 64, 0));
          return const ConsolidateNotesHardwareBatchResult.handedOff();
        },
        onClose: (v) => outcome = v,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('consolidate_confirm_button')));
      await tester.pump();
      await tester.pump();
      expect((handedId, outcome), (BigInt.from(42), ConsolidateNotesModalOutcome.handedOffToHardware));

      final discarded = <BigInt>[];
      for (final failUa in [true, false]) {
        final id = failUa ? 77 : 88;
        await _pumpDialog(
          tester,
          key: ValueKey('hw-fail-$id'),
          isHardware: true,
          service: _service(
            proposeBatch: ({required accountUuid, required sendFlowId, priorPendingOutputsCount = 0, targetNotesMax}) async =>
                _proposal(id),
            loadOwnUnifiedAddress: ({required accountUuid}) async => failUa ? throw StateError('UA') : 'u1own',
            discardProposal: ({required proposalId, required sendFlowId, required accountUuid, required logContext}) async =>
                discarded.add(proposalId),
          ),
          onStartHardwareBatch: ({
            required proposal, required sendFlowId, required ownUnifiedAddress,
            required targetNotesMax, required priorPendingOutputsCount,
          }) async => failUa ? const ConsolidateNotesHardwareBatchResult.handedOff() : throw StateError('boom'),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('consolidate_confirm_button')));
        await tester.pumpAndSettle();
        expect(find.text('Consolidation failed'), findsOneWidget);
      }
      expect(discarded, [BigInt.from(77), BigInt.from(88)]);
    });

    testWidgets('pauses on rejected broadcasts and distinguishes partial failures', (tester) async {
      var rejCalls = 0;
      ConsolidateNotesModalOutcome? pending;
      await _pumpDialog(
        tester,
        onClose: (value) => pending = value,
        service: _service(
          loadStatus: ({required accountUuid, int? requiredActionReduction}) async => _status(batchesNeededCount: 3),
          executeSoftwareBatch: ({required accountUuid, priorPendingOutputsCount = 0, targetNotesMax}) async {
            rejCalls += 1;
            return _batch('tx-rej', status: 'pending_broadcast', broadcastFailureKind: 'rejected',
                message: 'Broadcast rejected: invalid tx', needsMoreBatches: true);
          },
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('consolidate_confirm_button')));
      await tester.pumpAndSettle();
      expect(rejCalls, 1);
      expect(find.text('Consolidation paused'), findsOneWidget);
      expect(find.textContaining('will retry automatically'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('consolidate_back_to_send_button')));
      await tester.pump();
      expect(pending, ConsolidateNotesModalOutcome.pendingBroadcast);

      var partCalls = 0;
      ConsolidateNotesModalOutcome? outcome;
      await _pumpDialog(
        tester,
        key: const ValueKey('partial-dialog'),
        service: _service(
          executeSoftwareBatch: ({required accountUuid, priorPendingOutputsCount = 0, targetNotesMax}) async {
            if (++partCalls == 1) return _batch('tx-1', needsMoreBatches: true);
            throw Exception('grpc connect failed: connection refused');
          },
        ),
        onClose: (v) => outcome = v,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('consolidate_confirm_button')));
      await tester.pumpAndSettle();
      expect(find.text('Consolidation stopped'), findsOneWidget);
      expect(find.text('Consolidated 16 notes in 1 transaction before an error occurred.'), findsOneWidget);
      expect(find.text('Network error. Check your connection and try again.'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('consolidate_done_button')));
      await tester.pump();
      expect(outcome, ConsolidateNotesModalOutcome.completed);
    });

    testWidgets('hardware batch with needsMoreAfterConfirmation surfaces deferred-wave notice', (tester) async {
      await _pumpDialog(
        tester,
        key: const ValueKey('hw-deferred-wave'),
        isHardware: true,
        service: _service(
          proposeBatch: ({required accountUuid, required sendFlowId, priorPendingOutputsCount = 0, targetNotesMax}) async =>
              rust_sync.ConsolidationBatchProposalResult(
                proposalId: BigInt.from(99),
                poolName: 'ironwood',
                inputsCount: 16,
                outputZatoshi: BigInt.from(1000000),
                feeZatoshi: BigInt.from(80000),
                remainingSpendableNoteCount: 0,
                needsMoreBatches: false,
                needsMoreAfterConfirmation: true,
              ),
        ),
        onStartHardwareBatch: ({
          required proposal, required sendFlowId, required ownUnifiedAddress,
          required targetNotesMax, required priorPendingOutputsCount,
        }) async => ConsolidateNotesHardwareBatchResult(
          status: ConsolidateNotesHardwareBatchStatus.broadcasted,
          inputsConsolidated: proposal.inputsCount,
          needsMoreBatches: proposal.needsMoreBatches,
          needsMoreAfterConfirmation: proposal.needsMoreAfterConfirmation,
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('consolidate_confirm_button')));
      await tester.pumpAndSettle();

      expect(find.text('More consolidation needed'), findsOneWidget);
      expect(
        find.text('Consolidated 16 notes in 1 transaction. Wait for 2 confirmations, then consolidate the remaining notes before sending.'),
        findsOneWidget,
      );
    });
  });
}
