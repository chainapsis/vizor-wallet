import 'dart:async';

import 'package:flutter/material.dart'
    show Material, MaterialApp, MaterialType, Scaffold;
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zcash_wallet/src/core/l10n/app_language.dart';
import 'package:zcash_wallet/src/core/theme/app_theme.dart';
import 'package:zcash_wallet/src/features/airgapped_signing/widgets/airgapped_signing_modal.dart';
import 'package:zcash_wallet/src/features/send/services/note_consolidation_service.dart';
import 'package:zcash_wallet/src/features/send/widgets/consolidate_notes_dialog.dart';
import 'package:zcash_wallet/src/providers/account_models.dart';
import 'package:zcash_wallet/src/rust/api/sync.dart' as rust_sync;

const _consolidatableLimit = TxLimitExceededInfo(
  actionsRequired: 80, actionsMax: 64, bytesEstimated: 255300, bytesMax: 240000,
  consolidatable: true, message: 'This transaction requires 80 shielded actions.',
);

const _nonConsolidatableLimit = TxLimitExceededInfo(
  actionsRequired: 70, actionsMax: 64, bytesEstimated: 224000, bytesMax: 240000,
  consolidatable: false, message: 'This transaction requires 70 shielded actions.',
);

rust_sync.NoteConsolidationStatus _status({int batchesNeededCount = 2, int spendable = 80, int target = 64}) =>
    rust_sync.NoteConsolidationStatus(
      spendableNoteCount: spendable, orchardSpendableNoteCount: spendable, ironwoodSpendableNoteCount: 0,
      txActionsCountMax: 64, targetNotesMax: target, maxInputsPerBatch: 16,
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
  Nu9PreparationLoader? loadNu9Preparation,
  NoteConsolidationBatchProposer? proposeBatch,
  NoteConsolidationSoftwareBatchExecutor? executeSoftwareBatch,
  NoteConsolidationAddressLoader? loadOwnUnifiedAddress,
  NoteConsolidationProposalDiscarder? discardProposal,
  NoteConsolidationKeystoneRoundPreparer? prepareKeystoneRound,
  NoteConsolidationKeystoneRoundProver? proveKeystoneRound,
  NoteConsolidationKeystoneRoundCompleter? completeKeystoneRound,
  NoteConsolidationKeystoneRoundDiscarder? discardKeystoneRound,
}) => NoteConsolidationService(
  loadNu9Preparation: loadNu9Preparation,
  loadStatus: loadStatus ?? ({required accountUuid, int? requiredActionReduction}) async => _status(),
  proposeBatch: proposeBatch ??
      ({required accountUuid, required sendFlowId, int priorPendingOutputsCount = 0, int? targetNotesMax, nu9Approval}) =>
          throw UnimplementedError(),
  executeSoftwareBatch: executeSoftwareBatch ??
      ({required accountUuid, int priorPendingOutputsCount = 0, int? targetNotesMax, nu9Approval}) =>
          throw UnimplementedError(),
  loadOwnUnifiedAddress: loadOwnUnifiedAddress ?? ({required accountUuid}) async => 'u1own',
  refreshAfterSend: () async {},
  discardProposal: discardProposal ??
      ({required proposalId, required sendFlowId, required accountUuid, required logContext}) async {},
  prepareKeystoneRound: prepareKeystoneRound,
  proveKeystoneRound: proveKeystoneRound,
  completeKeystoneRound: completeKeystoneRound,
  discardKeystoneRound: discardKeystoneRound,
);

Future<void> _pumpDialog(
  WidgetTester tester, {
  Key? key,
  TxLimitExceededInfo? limitInfo = _consolidatableLimit,
  HardwareSignerKind? hardwareSignerKind,
  required NoteConsolidationService service,
  ConsolidateNotesHardwareBatchHandler? onStartHardwareBatch,
  ConsolidateNotesKeystoneBatchScanner? onScanKeystoneBatchResponse,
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
                accountUuid: hardwareSignerKind != null ? 'acct-hw' : 'acct-1',
                limitInfo: limitInfo,
                hardwareSignerKind: hardwareSignerKind,
                service: service,
                onStartHardwareBatch: onStartHardwareBatch,
                onScanKeystoneBatchResponse: onScanKeystoneBatchResponse,
                onClose: onClose ?? (_) {},
              ),
            ),
          ),
        ),
      ),
    ),
  ),
);

Nu9PreparationQuote _preparation() => Nu9PreparationQuote(
  status: _status(spendable: 40, target: 10),
  approvals: const ['first', 'second'],
);

void main() {
  group('Optional NU9 preparation', () {
    testWidgets('reviews the plan without submitting and returns to Home', (tester) async {
      final approved = <List<String>?>[];
      ConsolidateNotesModalOutcome? outcome;
      await _pumpDialog(
        tester,
        limitInfo: null,
        service: _service(
          loadNu9Preparation: ({required accountUuid}) async => _preparation(),
          executeSoftwareBatch: ({
            required accountUuid, priorPendingOutputsCount = 0, targetNotesMax, nu9Approval,
          }) async {
            expect(priorPendingOutputsCount, approved.length);
            expect(targetNotesMax, 10);
            approved.add(nu9Approval);
            return _batch('tx-${approved.length}', needsMoreBatches: approved.length == 1);
          },
        ),
        onClose: (result) => outcome = result,
      );
      await tester.pumpAndSettle();
      expect(approved, isEmpty);
      expect(find.text('40 notes'), findsOneWidget);
      expect(find.text('10 notes'), findsOneWidget);
      expect(find.text('Estimated total fee'), findsOneWidget);
      expect(find.textContaining('optional'), findsOneWidget);
      expect(find.text('0.0016 ZEC'), findsOneWidget);
      expect(find.text('Cancel'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('consolidate_confirm_button')));
      await tester.pumpAndSettle();
      expect(approved, [['first', 'second'], ['second']]);
      expect(find.textContaining('payment'), findsNothing);
      expect(find.textContaining('2 confirmations'), findsOneWidget);
      await tester.tap(find.text('Done'));
      expect(outcome, ConsolidateNotesModalOutcome.completed);
    });

    testWidgets('NU9 Stop reports exactly the sent part of the reviewed plan', (tester) async {
      final first = Completer<rust_sync.ConsolidationBatchResult>();
      var calls = 0;
      await _pumpDialog(tester, limitInfo: null, service: _service(
        loadNu9Preparation: ({required accountUuid}) async => _preparation(),
        executeSoftwareBatch: ({
          required accountUuid, priorPendingOutputsCount = 0, targetNotesMax, nu9Approval,
        }) {
          calls++;
          return first.future;
        },
      ));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('consolidate_confirm_button')));
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('consolidate_stop_button')));
      first.complete(_batch('first', needsMoreBatches: true));
      await tester.pumpAndSettle();
      expect(calls, 1);
      expect(find.text('Consolidation stopped'), findsOneWidget);
      expect(find.text('Sent 1 of 2 transactions.'), findsOneWidget);
    });

    testWidgets('never falls back to Send when the optional quote disappears', (tester) async {
      await _pumpDialog(tester, limitInfo: null, service: _service());
      await tester.pumpAndSettle();
      expect(find.textContaining('no longer available'), findsOneWidget);
      expect(find.byKey(const ValueKey('consolidate_confirm_button')), findsNothing);
    });

    testWidgets('a changed NU9 proposal reloads the review without signing', (tester) async {
      var quotes = 0;
      var proposals = 0;
      await _pumpDialog(
        tester, limitInfo: null, hardwareSignerKind: HardwareSignerKind.ledger,
        service: _service(
          loadNu9Preparation: ({required accountUuid}) async {
            quotes++;
            return _preparation();
          },
          proposeBatch: ({
            required accountUuid, required sendFlowId,
            priorPendingOutputsCount = 0, targetNotesMax, nu9Approval,
          }) async {
            proposals++;
            throw StateError('NU9 preparation plan changed');
          },
        ),
        onStartHardwareBatch: ({
          required proposal, required sendFlowId, required ownUnifiedAddress,
          required targetNotesMax, required priorPendingOutputsCount,
        }) async => fail('A replaced plan must not sign'),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('consolidate_confirm_button')));
      await tester.pumpAndSettle();
      expect(find.textContaining('plan has changed'), findsOneWidget);
      expect(quotes, 2);
      expect(proposals, 1);
    });

    testWidgets('Keystone keeps the reviewed target across separate scans', (tester) async {
      final approved = <List<String>?>[];
      ConsolidateNotesModalOutcome? completed;
      await _pumpDialog(
        tester, limitInfo: null, hardwareSignerKind: HardwareSignerKind.keystone,
        onClose: (value) => completed = value,
        service: _service(
          loadNu9Preparation: ({required accountUuid}) async => _preparation(),
          prepareKeystoneRound: ({
            required accountUuid, priorPendingOutputsCount = 0, targetNotesMax, nu9Approval,
          }) async {
            expect(priorPendingOutputsCount, approved.length);
            expect(targetNotesMax, 10);
            approved.add(nu9Approval);
            return rust_sync.KeystoneConsolidationRoundResult(
              requestId: 'scan-${approved.length}', poolName: 'orchard',
              batchCount: 1, totalInputsCount: 16,
              totalOutputZatoshi: BigInt.from(1000000),
              totalFeeZatoshi: BigInt.from(80000),
              remainingSpendableNoteCount: 40 - 16 * approved.length,
              needsMoreRounds: approved.length == 1,
              urParts: const ['UR:ZCASH-SIGN-BATCH/TESTDATA'], messages: const [],
            );
          },
          proveKeystoneRound: ({required requestId}) async {},
          completeKeystoneRound: ({required accountUuid, required requestId, required responseCbor}) async =>
              rust_sync.KeystoneConsolidationCompleteResult(
                txids: [requestId], status: 'broadcasted',
                broadcastedCount: 1, totalCount: 1, inputsConsolidatedCount: 16,
                remainingSpendableNoteCount: 40 - 16 * approved.length,
                needsMoreRounds: approved.length == 1, needsMoreAfterConfirmation: false,
              ),
        ),
        onScanKeystoneBatchResponse: () async => const [0xa1, 0x01],
      );
      await tester.pumpAndSettle();
      for (var round = 0; round < 2; round++) {
        await tester.tap(find.byKey(const ValueKey('consolidate_confirm_button')));
        await tester.pump();
        await tester.pump();
        await tester.tap(find.byKey(const ValueKey('keystone_signing_primary_action')));
        await tester.pumpAndSettle();
      }
      expect(approved, [['first', 'second'], ['second']]);
      expect(completed, ConsolidateNotesModalOutcome.completed);
    });

    for (final signer in [HardwareSignerKind.ledger, HardwareSignerKind.vault]) {
      testWidgets('$signer releases the reviewed proposal on Back without signing', (tester) async {
        var releases = 0;
        await _pumpDialog(
          tester, limitInfo: null, hardwareSignerKind: signer,
          service: _service(
            loadNu9Preparation: ({required accountUuid}) async => _preparation(),
            proposeBatch: ({
              required accountUuid, required sendFlowId,
              priorPendingOutputsCount = 0, targetNotesMax, nu9Approval,
            }) async => _proposal(1),
            discardProposal: ({required proposalId, required sendFlowId, required accountUuid, required logContext}) async {
              releases++;
            },
          ),
          onStartHardwareBatch: ({
            required proposal, required sendFlowId, required ownUnifiedAddress,
            required targetNotesMax, required priorPendingOutputsCount,
          }) async => fail('Back must not sign'),
        );
        await tester.pumpAndSettle();
        final review = find.byKey(const ValueKey('consolidate_confirm_button'));
        await tester.tap(review);
        await tester.pumpAndSettle();
        expect(find.text('Notes to combine'), findsOneWidget);
        if (signer == HardwareSignerKind.vault) {
          expect(find.text('View Vizor Vault signing request'), findsOneWidget);
        }
        await tester.tap(find.byKey(const ValueKey('nu9_back_to_review')));
        await tester.pumpAndSettle();
        expect(releases, 1);
        expect(review, findsOneWidget);
      });

      testWidgets('$signer stops at uncertain receipts and preserves Send guidance', (tester) async {
        var approvals = 0;
        await _pumpDialog(
          tester, limitInfo: null, hardwareSignerKind: signer,
          service: _service(
            loadNu9Preparation: ({required accountUuid}) async => _preparation(),
            proposeBatch: ({
              required accountUuid, required sendFlowId,
              priorPendingOutputsCount = 0, targetNotesMax, nu9Approval,
            }) async => _proposal(++approvals),
          ),
          onStartHardwareBatch: ({
            required proposal, required sendFlowId, required ownUnifiedAddress,
            required targetNotesMax, required priorPendingOutputsCount,
          }) async => ConsolidateNotesHardwareBatchResult(
            status: ConsolidateNotesHardwareBatchStatus.broadcasted,
            hasPendingBroadcast: true,
            statusMessage: signer == HardwareSignerKind.vault
                ? 'Check Activity before sending again.' : null,
            needsMoreBatches: true,
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('consolidate_confirm_button')));
        await tester.pumpAndSettle();
        expect(find.text('Sign transaction 1 of 2'), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('nu9_approve_transaction')));
        await tester.pumpAndSettle();
        expect(find.text(signer == HardwareSignerKind.vault
            ? 'Check Activity before sending again.'
            : 'The last transaction may have been sent. Check Activity before starting another consolidation.'), findsOneWidget);
        expect(find.textContaining('retry automatically'), findsNothing);
        expect(find.text('Sign next batch'), findsNothing);
        expect(approvals, 1);
        expect(find.text('Done'), findsOneWidget);
      });

      testWidgets('$signer signs each approved batch without replacing the quote', (tester) async {
        var reviews = 0;
        ConsolidateNotesModalOutcome? completed;
        final approved = <List<String>?>[];
        await _pumpDialog(
          tester, limitInfo: null, hardwareSignerKind: signer,
          onClose: (value) => completed = value,
          service: _service(
            loadNu9Preparation: ({required accountUuid}) async {
              reviews++;
              return _preparation();
            },
            proposeBatch: ({
              required accountUuid, required sendFlowId,
              priorPendingOutputsCount = 0, targetNotesMax, nu9Approval,
            }) async {
              expect(priorPendingOutputsCount, approved.length);
              approved.add(nu9Approval);
              return _proposal(approved.length);
            },
          ),
          onStartHardwareBatch: ({
            required proposal, required sendFlowId, required ownUnifiedAddress,
            required targetNotesMax, required priorPendingOutputsCount,
          }) async => const ConsolidateNotesHardwareBatchResult(
            status: ConsolidateNotesHardwareBatchStatus.broadcasted,
            inputsConsolidated: 16, needsMoreBatches: true,
          ),
        );
        await tester.pumpAndSettle();
        final confirm = find.byKey(const ValueKey('consolidate_confirm_button'));
        expect(find.textContaining('2 transactions'), findsOneWidget);
        await tester.tap(confirm);
        await tester.pumpAndSettle();
        expect(find.text('Sign transaction 1 of 2'), findsOneWidget);
        expect(find.text('0.0008 ZEC'), findsOneWidget);
        final authorize = find.byKey(const ValueKey('nu9_approve_transaction'));
        await tester.tap(authorize);
        await tester.pumpAndSettle();
        expect(find.textContaining('1 transaction'), findsWidgets);
        expect(find.text('Sign next transaction'), findsOneWidget);
        expect(approved, [['first', 'second']]);
        await tester.tap(confirm);
        await tester.pumpAndSettle();
        expect(find.text('Sign transaction 2 of 2'), findsOneWidget);
        await tester.tap(authorize);
        await tester.pumpAndSettle();
        expect(approved.last, ['second']);
        expect(reviews, 1);
        expect(completed, ConsolidateNotesModalOutcome.completed);
      });
    }
  });
  group('ConsolidateNotesDialog', () {
    testWidgets('software flow confirms, shows batch progress, and reaches 2-confirmation completion', (tester) async {
      var calls = 0;
      ConsolidateNotesModalOutcome? outcome;
      final batch1 = Completer<rust_sync.ConsolidationBatchResult>();
      final batch2 = Completer<rust_sync.ConsolidationBatchResult>();

      await _pumpDialog(
        tester,
        service: _service(
          executeSoftwareBatch: ({required accountUuid, priorPendingOutputsCount = 0, targetNotesMax, nu9Approval}) =>
              (++calls == 1 ? batch1 : batch2).future,
        ),
        onClose: (v) => outcome = v,
      );
      await tester.pumpAndSettle();
      expect(find.text('Consolidate notes first'), findsOneWidget);
      expect(
        find.text(
          'This payment requires spending more notes at once than one '
          'transaction allows. Consolidate your notes first, then return to send.',
        ),
        findsOneWidget,
      );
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
          executeSoftwareBatch: ({required accountUuid, priorPendingOutputsCount = 0, targetNotesMax, nu9Approval}) =>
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

    testWidgets('Ledger hardware handoff succeeds and early failures guarantee discardProposal', (tester) async {
      ConsolidateNotesModalOutcome? outcome;
      BigInt? handedId;
      await _pumpDialog(
        tester,
        hardwareSignerKind: HardwareSignerKind.ledger,
        service: _service(
          proposeBatch: ({required accountUuid, required sendFlowId, priorPendingOutputsCount = 0, targetNotesMax, nu9Approval}) async =>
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
      expect(find.text('Your Ledger signs one transaction at a time.'), findsOneWidget);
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
          hardwareSignerKind: HardwareSignerKind.ledger,
          service: _service(
            proposeBatch: ({required accountUuid, required sendFlowId, priorPendingOutputsCount = 0, targetNotesMax, nu9Approval}) async =>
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

    testWidgets(
      'Keystone stops at the target even with a stale continuation flag',
      (tester) async {
        final reductions = <int?>[];
        final priors = <int>[];
        await _pumpDialog(
          tester,
          hardwareSignerKind: HardwareSignerKind.keystone,
          limitInfo: const TxLimitExceededInfo(
            actionsRequired: 149,
            actionsMax: 32,
            bytesEstimated: 255300,
            bytesMax: 240000,
            consolidatable: true,
            message: 'Too many notes.',
          ),
          service: _service(
            loadStatus:
                ({required accountUuid, requiredActionReduction}) async {
                  reductions.add(requiredActionReduction);
                  return _status(
                    spendable: [149, 85, 25][priors.length],
                    target: 32,
                  );
                },
            prepareKeystoneRound:
                ({
                  required accountUuid,
                  priorPendingOutputsCount = 0,
                  targetNotesMax,
                  nu9Approval,
                }) async {
                  priors.add(priorPendingOutputsCount);
                  return rust_sync.KeystoneConsolidationRoundResult(
                    requestId: 'round-${priors.length}',
                    poolName: 'ironwood',
                    batchCount: 4,
                    totalInputsCount: 64,
                    totalOutputZatoshi: BigInt.from(6080000),
                    totalFeeZatoshi: BigInt.from(320000),
                    remainingSpendableNoteCount: priors.length == 1 ? 85 : 21,
                    needsMoreRounds: priors.length == 1,
                    urParts: const ['UR:ZCASH-SIGN-BATCH/TESTDATA'],
                    messages: const [],
                  );
                },
            proveKeystoneRound: ({required requestId}) async {},
            completeKeystoneRound:
                ({
                  required accountUuid,
                  required requestId,
                  required responseCbor,
                }) async => rust_sync.KeystoneConsolidationCompleteResult(
                  txids: List.generate(4, (i) => '$requestId-$i'),
                  status: 'broadcasted',
                  broadcastedCount: 4,
                  totalCount: 4,
                  inputsConsolidatedCount: 64,
                  // The first four outputs confirmed during the second scan.
                  remainingSpendableNoteCount: priors.length == 1 ? 85 : 25,
                  needsMoreRounds: true,
                  needsMoreAfterConfirmation: false,
                ),
          ),
          onScanKeystoneBatchResponse: () async => const [0xa1, 0x01],
        );
        await tester.pumpAndSettle();
        for (var round = 0; round < 2; round++) {
          await tester.tap(
            find.byKey(const ValueKey('consolidate_confirm_button')),
          );
          await tester.pump();
          await tester.pump();
          await tester.tap(
            find.byKey(const ValueKey('keystone_signing_primary_action')),
          );
          await tester.pumpAndSettle();
        }
        expect(priors, [0, 4]);
        expect(reductions, [117, 57]);
        expect(find.text('Waiting for confirmation'), findsOneWidget);
        expect(find.text('Sign next batch'), findsNothing);
      },
    );

    testWidgets('Keystone multi-tx batch QR signing runs multi-round and discards on cancel/dispose', (tester) async {
      final seenPriors = <int>[];
      final provedIds = <String>[];
      final discardedIds = <String>[];
      final prove1 = Completer<void>();
      final prove2 = Completer<void>();
      var roundNum = 0;
      ConsolidateNotesModalOutcome? outcome;

      await _pumpDialog(
        tester,
        hardwareSignerKind: HardwareSignerKind.keystone,
        service: _service(
          loadStatus: ({required accountUuid, requiredActionReduction}) async =>
              _status(spendable: roundNum == 0 ? 80 : 49, target: 40),
          prepareKeystoneRound: ({required accountUuid, priorPendingOutputsCount = 0, targetNotesMax, nu9Approval}) async {
            seenPriors.add(priorPendingOutputsCount);
            roundNum += 1;
            return rust_sync.KeystoneConsolidationRoundResult(
              requestId: 'req-$roundNum',
              poolName: 'orchard',
              batchCount: roundNum == 1 ? 2 : 1,
              totalInputsCount: roundNum == 1 ? 32 : 16,
              totalOutputZatoshi: BigInt.from(2000000),
              totalFeeZatoshi: BigInt.from(roundNum == 1 ? 160000 : 80000),
              remainingSpendableNoteCount: roundNum == 1 ? 48 : 33,
              needsMoreRounds: roundNum == 1,
              urParts: const ['UR:ZCASH-SIGN-BATCH/TESTDATA'],
              messages: const [],
            );
          },
          proveKeystoneRound: ({required requestId}) {
            provedIds.add(requestId);
            return requestId == 'req-1' ? prove1.future : prove2.future;
          },
          completeKeystoneRound: ({required accountUuid, required requestId, required responseCbor}) async {
            expect(responseCbor, const [0xa1, 0x01, 0x02]);
            if (requestId == 'req-1') {
              return const rust_sync.KeystoneConsolidationCompleteResult(
                txids: ['tx-k1', 'tx-k2'],
                status: 'broadcasted',
                broadcastedCount: 2,
                totalCount: 2,
                inputsConsolidatedCount: 32,
                remainingSpendableNoteCount: 48,
                needsMoreRounds: true,
                needsMoreAfterConfirmation: false,
              );
            }
            return const rust_sync.KeystoneConsolidationCompleteResult(
              txids: ['tx-k3'],
              status: 'broadcasted',
              broadcastedCount: 1,
              totalCount: 1,
              inputsConsolidatedCount: 16,
              remainingSpendableNoteCount: 0,
              needsMoreRounds: false,
              needsMoreAfterConfirmation: false,
            );
          },
          discardKeystoneRound: ({required accountUuid, required requestId}) async {
            expect(accountUuid, 'acct-hw');
            discardedIds.add(requestId);
          },
        ),
        onScanKeystoneBatchResponse: () async => const [0xa1, 0x01, 0x02],
        onClose: (v) => outcome = v,
      );
      await tester.pumpAndSettle();
      expect(
        find.text('Keystone can sign multiple consolidation transactions in one QR scan.'),
        findsOneWidget,
      );

      // Round 1: prepare -> background prove starts -> QR modal shown -> scan -> complete with needsMoreRounds.
      await tester.tap(find.byKey(const ValueKey('consolidate_confirm_button')));
      await tester.pump();
      await tester.pump();
      expect(find.byType(AirgappedSigningModal), findsOneWidget);
      expect(find.text('Sign 2 consolidation transactions'), findsOneWidget);
      expect(find.text('32 notes · 0.0016 ZEC fee'), findsOneWidget);
      expect(provedIds, ['req-1']);

      prove1.complete();
      await tester.tap(find.byKey(const ValueKey('keystone_signing_primary_action')));
      await tester.pumpAndSettle();
      expect(find.text('Consolidated 32 notes in 2 transactions so far.'), findsOneWidget);
      expect(find.text('Sign next batch'), findsOneWidget);
      expect(find.text('Done for now'), findsOneWidget);

      // One of the two earlier outputs has already become spendable.
      await tester.tap(find.byKey(const ValueKey('consolidate_confirm_button')));
      await tester.pump();
      await tester.pump();
      expect(find.text('Sign 1 consolidation transaction'), findsOneWidget);
      expect(seenPriors, [0, 1]);
      expect(provedIds, ['req-1', 'req-2']);

      prove2.complete();
      await tester.tap(find.byKey(const ValueKey('keystone_signing_primary_action')));
      await tester.pumpAndSettle();
      expect(find.text('Waiting for confirmation'), findsOneWidget);
      expect(
        find.text('Consolidated 48 notes in 3 transactions. Wait for 2 confirmations, then review and send your payment.'),
        findsOneWidget,
      );
      await tester.tap(find.byKey(const ValueKey('consolidate_back_to_send_button')));
      await tester.pump();
      expect(outcome, ConsolidateNotesModalOutcome.completed);
      expect(discardedIds, isEmpty);

      // Cancel and dispose both discard active requestId.
      var cleanupRound = 0;
      await _pumpDialog(
        tester,
        key: const ValueKey('keystone-cleanup'),
        hardwareSignerKind: HardwareSignerKind.keystone,
        service: _service(
          prepareKeystoneRound: ({required accountUuid, priorPendingOutputsCount = 0, targetNotesMax, nu9Approval}) async =>
              rust_sync.KeystoneConsolidationRoundResult(
                requestId: 'req-clean-${++cleanupRound}',
                poolName: 'orchard',
                batchCount: 1,
                totalInputsCount: 16,
                totalOutputZatoshi: BigInt.from(1000000),
                totalFeeZatoshi: BigInt.from(80000),
                remainingSpendableNoteCount: 64,
                needsMoreRounds: false,
                urParts: const ['UR:ZCASH-SIGN-BATCH/CLEAN'],
                messages: const [],
              ),
          proveKeystoneRound: ({required requestId}) => Completer<void>().future,
          discardKeystoneRound: ({required accountUuid, required requestId}) async {
            expect(accountUuid, 'acct-hw');
            discardedIds.add(requestId);
          },
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('consolidate_confirm_button')));
      await tester.pump();
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('keystone_signing_secondary_action')));
      await tester.pumpAndSettle();
      expect(discardedIds, ['req-clean-1']);

      await tester.tap(find.byKey(const ValueKey('consolidate_confirm_button')));
      await tester.pump();
      await tester.pump();
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      expect(discardedIds, ['req-clean-1', 'req-clean-2']);
    });

    testWidgets('pauses on rejected broadcasts and distinguishes partial failures', (tester) async {
      var rejCalls = 0;
      ConsolidateNotesModalOutcome? pending;
      await _pumpDialog(
        tester,
        onClose: (value) => pending = value,
        service: _service(
          loadStatus: ({required accountUuid, int? requiredActionReduction}) async => _status(batchesNeededCount: 3),
          executeSoftwareBatch: ({required accountUuid, priorPendingOutputsCount = 0, targetNotesMax, nu9Approval}) async {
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
          executeSoftwareBatch: ({required accountUuid, priorPendingOutputsCount = 0, targetNotesMax, nu9Approval}) async {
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
        hardwareSignerKind: HardwareSignerKind.ledger,
        service: _service(
          proposeBatch: ({required accountUuid, required sendFlowId, priorPendingOutputsCount = 0, targetNotesMax, nu9Approval}) async =>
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

    for (final failFirst in [false, true]) {
      testWidgets('Keystone releases a stale reservation before requote (retry: $failFirst)', (tester) async {
        final events = <String>[];
        final balanceRefresh = Completer<void>();
        await _pumpDialog(
          tester,
          hardwareSignerKind: HardwareSignerKind.keystone,
          service: _service(
            prepareKeystoneRound: ({required accountUuid, priorPendingOutputsCount = 0, targetNotesMax, nu9Approval}) async =>
                rust_sync.KeystoneConsolidationRoundResult(
                  requestId: 'stale', poolName: 'orchard', batchCount: 1, totalInputsCount: 16,
                  totalOutputZatoshi: BigInt.from(1000000), totalFeeZatoshi: BigInt.from(80000),
                  remainingSpendableNoteCount: 65, needsMoreRounds: false,
                  urParts: const [], messages: const [],
                ),
            discardKeystoneRound: ({required accountUuid, required requestId}) async {
              expect(accountUuid, 'acct-hw');
              events.add(requestId);
              if (failFirst && events.length == 1) throw StateError('busy');
              await balanceRefresh.future;
            },
          ),
          onClose: (outcome) => events.add(outcome.name),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('consolidate_confirm_button')));
        await tester.pump();
        await tester.pump();
        if (failFirst) {
          expect(events, ['stale']);
          expect(find.text('Could not finish cancellation. Try again.'), findsOneWidget);
          await tester.tap(find.text('Retry'));
          await tester.pumpAndSettle();
        }
        expect(events, ['stale', if (failFirst) 'stale']);
        balanceRefresh.complete();
        await tester.pump();
        expect(events, ['stale', if (failFirst) 'stale', 'requote']);
      });
    }

    for (final status in ['broadcasted', 'broadcast_unknown', 'broadcasted_storage_failed', 'partial_storage_failed', 'partial_broadcast']) {
      testWidgets('Keystone batch stops with appropriate guidance for $status', (tester) async {
        ConsolidateNotesModalOutcome? outcome;
        final unknown = status == 'broadcast_unknown';
        final partial = status.startsWith('partial_');
        var attempts = 0;
        await _pumpDialog(
          tester,
          key: const ValueKey('ks-deferred-wave'),
          hardwareSignerKind: HardwareSignerKind.keystone,
          service: _service(
            prepareKeystoneRound: ({required accountUuid, priorPendingOutputsCount = 0, targetNotesMax, nu9Approval}) async =>
                rust_sync.KeystoneConsolidationRoundResult(
                  requestId: 'req-deferred',
                  poolName: 'ironwood',
                  batchCount: 2,
                  totalInputsCount: 32,
                  totalOutputZatoshi: BigInt.from(2000000),
                  totalFeeZatoshi: BigInt.from(160000),
                  remainingSpendableNoteCount: 48,
                  needsMoreRounds: false,
                  urParts: const ['UR:ZCASH-SIGN-BATCH/DEFERRED'],
                  messages: const [],
                ),
            proveKeystoneRound: ({required requestId}) async {},
            completeKeystoneRound: ({required accountUuid, required requestId, required responseCbor}) async {
              if (status == 'broadcasted' && ++attempts == 1) {
                return const rust_sync.KeystoneConsolidationCompleteResult(
                  txids: [], status: 'retryable', broadcastedCount: 0, totalCount: 2,
                  inputsConsolidatedCount: 0, remainingSpendableNoteCount: 0,
                  needsMoreRounds: false, needsMoreAfterConfirmation: false,
                );
              }
              return rust_sync.KeystoneConsolidationCompleteResult(
                txids: ['tx-d1', if (!partial && !unknown) 'tx-d2'],
                status: status,
                broadcastedCount: unknown ? 0 : partial ? 1 : 2,
                totalCount: 2,
                inputsConsolidatedCount: unknown ? 0 : partial ? 16 : 32,
                remainingSpendableNoteCount: 0,
                needsMoreRounds: status != 'broadcasted',
                needsMoreAfterConfirmation: status == 'broadcasted',
              );
            },
          ),
          onClose: (v) => outcome = v,
          onScanKeystoneBatchResponse: () async => const [0xa1, 0x01],
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('consolidate_confirm_button')));
        await tester.pump();
        await tester.pump();
        await tester.tap(find.byKey(const ValueKey('keystone_signing_primary_action')));
        // The signing modal continues animating behind the retry prompt.
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));

        if (unknown) {
          expect(find.byKey(const ValueKey('consolidate_done_summary')), findsOneWidget);
        } else if (status == 'partial_broadcast') {
          expect(find.textContaining('Stopped after consolidating 16 notes'), findsOneWidget);
          expect(find.textContaining('retry automatically'), findsNothing);
        } else if (status.endsWith('storage_failed')) {
          expect(find.textContaining('Do not send them again'), findsOneWidget);
        } else {
          await tester.tap(find.byKey(const ValueKey('consolidation_retry')));
          await tester.pumpAndSettle();
          expect(attempts, 2);
          expect(find.text('More consolidation needed'), findsOneWidget);
          expect(
            find.text('Consolidated 32 notes in 2 transactions. Wait for 2 confirmations, then consolidate the remaining notes before sending.'),
            findsOneWidget,
          );
        }
        await tester.tap(find.byKey(const ValueKey('consolidate_back_to_send_button')));
        expect(outcome, switch (status) {
          'broadcast_unknown' => ConsolidateNotesModalOutcome.pendingBroadcast,
          'partial_storage_failed' => ConsolidateNotesModalOutcome.partialStorageFailed,
          'broadcasted_storage_failed' => ConsolidateNotesModalOutcome.storageFailed,
          _ => ConsolidateNotesModalOutcome.completed,
        });
      });
    }
  });
}
