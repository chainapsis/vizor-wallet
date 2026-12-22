@Tags(['mobile'])
library;

import 'package:flutter/material.dart' show MaterialApp, Scaffold;
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zcash_wallet/src/core/l10n/app_language.dart';
import 'package:zcash_wallet/src/core/layout/app_form_factor.dart';
import 'package:zcash_wallet/src/core/layout/mobile/app_mobile_sheet.dart';
import 'package:zcash_wallet/src/core/theme/app_theme.dart';
import 'package:zcash_wallet/src/core/widgets/app_button.dart';
import 'package:zcash_wallet/src/core/widgets/mobile/mobile_surface_card.dart';
import 'package:zcash_wallet/src/features/send/services/note_consolidation_service.dart';
import 'package:zcash_wallet/src/features/send/widgets/consolidate_notes_dialog.dart';
import 'package:zcash_wallet/src/rust/api/sync.dart' as rust_sync;

import '../../support/app_test_fonts.dart';

void main() {
  setUpAll(loadAppTestFonts);

  testWidgets(
    'showConsolidateNotesModal renders mobile sheet with mobile tokens and completes consolidation',
    (tester) async {
      expect(kAppFormFactor, AppFormFactor.mobile);
      tester.view.physicalSize = const Size(320, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      ConsolidateNotesModalOutcome? modalOutcome;

      final service = NoteConsolidationService(
        loadStatus: ({required accountUuid, int? requiredActionReduction}) async =>
            rust_sync.NoteConsolidationStatus(
              spendableNoteCount: 80, orchardSpendableNoteCount: 80, ironwoodSpendableNoteCount: 0,
              txActionsCountMax: 32, targetNotesMax: 32, maxInputsPerBatch: 16,
              batchesNeededCount: 2, notesToConsolidateCount: 32,
              estimatedTotalFeeZatoshi: BigInt.from(160000), canConsolidate: true, poolName: 'orchard',
            ),
        proposeBatch: ({required accountUuid, required sendFlowId, int priorPendingOutputsCount = 0, int? targetNotesMax}) =>
            throw UnimplementedError(),
        executeSoftwareBatch: ({required accountUuid, int priorPendingOutputsCount = 0, int? targetNotesMax}) async =>
            rust_sync.ConsolidationBatchResult(
              txid: 'tx-mobile-1', status: 'broadcasted', inputsConsolidatedCount: 16,
              outputZatoshi: BigInt.from(1000000), feeZatoshi: BigInt.from(80000),
              remainingSpendableNoteCount: 30, needsMoreBatches: false,
            ),
        loadOwnUnifiedAddress: ({required accountUuid}) async => 'u1own',
        refreshAfterSend: () async {},
      );

      await tester.pumpWidget(
        ProviderScope(
          child: AppTheme(
            data: AppThemeData.dark,
            child: MaterialApp(
              localizationsDelegates: appLocalizationsDelegates,
              home: Scaffold(
                body: Builder(
                  builder: (context) => Center(
                    child: AppButton(
                      key: const ValueKey('open_sheet'),
                      onPressed: () async {
                        modalOutcome = await showConsolidateNotesModal(
                          context: context,
                          accountUuid: 'acct-mobile',
                          limitInfo: const TxLimitExceededInfo(
                            actionsRequired: 80, actionsMax: 32, bytesEstimated: 255300, bytesMax: 240000,
                            consolidatable: true, message: 'This transaction requires 80 shielded actions.',
                          ),
                          service: service,
                        );
                      },
                      child: const Text('Open'),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.byKey(const ValueKey('open_sheet')));
      await tester.pumpAndSettle();
      expect(find.byType(MobileModalScaffold), findsOneWidget);
      expect(find.text('Consolidate notes first'), findsOneWidget);
      expect(find.textContaining('Consolidate your notes'), findsOneWidget);
      expect(find.text('0.0016 ZEC'), findsOneWidget);
      final summary = find.ancestor(
        of: find.text('0.0016 ZEC'),
        matching: find.byType(MobileSurfaceCard),
      );
      expect(summary, findsOneWidget);
      final summaryTexts = tester.widgetList<Text>(
        find.descendant(of: summary, matching: find.byType(Text)),
      );
      expect(summaryTexts, hasLength(6));
      for (final text in summaryTexts) {
        expect(
          text.style?.fontSize,
          AppTypography.labelLarge.fontSize,
          reason: text.data,
        );
      }

      // Mobile guidance text must be >= 16px (AppTypography.bodyMedium).
      final guidanceText = tester.widget<Text>(
        find.textContaining('2 confirmations'),
      );
      expect(guidanceText.style?.fontSize, greaterThanOrEqualTo(16));

      await tester.tap(find.byKey(const ValueKey('consolidate_confirm_button')));
      await tester.pumpAndSettle();
      expect(find.text('Waiting for confirmation'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('consolidate_back_to_send_button')));
      await tester.pumpAndSettle();
      expect(modalOutcome, ConsolidateNotesModalOutcome.completed);
      expect(find.byType(MobileModalScaffold), findsNothing);
    },
  );

  testWidgets(
    'mobile hardware handoff dismisses root sheet before pushing signing route',
    (tester) async {
      expect(kAppFormFactor, AppFormFactor.mobile);
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      final events = <String>[];
      var sheetWasDismissedBeforePush = false;

      final service = NoteConsolidationService(
        loadStatus: ({required accountUuid, int? requiredActionReduction}) async =>
            rust_sync.NoteConsolidationStatus(
              spendableNoteCount: 80, orchardSpendableNoteCount: 80, ironwoodSpendableNoteCount: 0,
              txActionsCountMax: 32, targetNotesMax: 32, maxInputsPerBatch: 16,
              batchesNeededCount: 2, notesToConsolidateCount: 32,
              estimatedTotalFeeZatoshi: BigInt.from(160000), canConsolidate: true, poolName: 'orchard',
            ),
        proposeBatch: ({required accountUuid, required sendFlowId, int priorPendingOutputsCount = 0, int? targetNotesMax}) async =>
            rust_sync.ConsolidationBatchProposalResult(
              proposalId: BigInt.from(55), poolName: 'ironwood', inputsCount: 16,
              outputZatoshi: BigInt.from(1000000), feeZatoshi: BigInt.from(80000),
              remainingSpendableNoteCount: 40, needsMoreBatches: true,
              needsMoreAfterConfirmation: false,
            ),
        executeSoftwareBatch: ({required accountUuid, int priorPendingOutputsCount = 0, int? targetNotesMax}) =>
            throw UnimplementedError(),
        loadOwnUnifiedAddress: ({required accountUuid}) async => 'u1own',
        refreshAfterSend: () async {},
      );

      await tester.pumpWidget(
        ProviderScope(
          child: AppTheme(
            data: AppThemeData.dark,
            child: MaterialApp(
              localizationsDelegates: appLocalizationsDelegates,
              home: Scaffold(
                body: Builder(
                  builder: (context) => Center(
                    child: AppButton(
                      key: const ValueKey('open_hw_sheet'),
                      onPressed: () async {
                        BigInt? handedProposalId;
                        final outcome = await showConsolidateNotesModal(
                          context: context,
                          accountUuid: 'acct-hw',
                          limitInfo: const TxLimitExceededInfo(
                            actionsRequired: 80, actionsMax: 32, bytesEstimated: 255300, bytesMax: 240000,
                            consolidatable: true, message: 'Too many actions',
                          ),
                          isHardware: true,
                          service: service,
                          onStartHardwareBatch: ({
                            required proposal, required sendFlowId, required ownUnifiedAddress,
                            required targetNotesMax, required priorPendingOutputsCount,
                          }) async {
                            handedProposalId = proposal.proposalId;
                            events.add('prepared');
                            return const ConsolidateNotesHardwareBatchResult.handedOff();
                          },
                        );
                        events.add('sheet_closed:${outcome.name}');
                        if (outcome == ConsolidateNotesModalOutcome.handedOffToHardware &&
                            handedProposalId != null) {
                          // Verify the root-navigator sheet has already popped
                          // before pushing the hardware signing route.
                          sheetWasDismissedBeforePush =
                              !Navigator.of(context, rootNavigator: true).canPop();
                          events.add('push_signer:$handedProposalId');
                        }
                      },
                      child: const Text('Open HW'),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.byKey(const ValueKey('open_hw_sheet')));
      await tester.pumpAndSettle();
      expect(find.byType(MobileModalScaffold), findsOneWidget);

      // Hardware guidance text on mobile must also be >= 16px.
      final hwGuidance = tester.widget<Text>(
        find.text('Your hardware wallet signs one transaction at a time.'),
      );
      expect(hwGuidance.style?.fontSize, greaterThanOrEqualTo(16));

      await tester.tap(find.byKey(const ValueKey('consolidate_confirm_button')));
      await tester.pumpAndSettle();

      expect(find.byType(MobileModalScaffold), findsNothing);
      expect(sheetWasDismissedBeforePush, isTrue);
      expect(events, [
        'prepared',
        'sheet_closed:handedOffToHardware',
        'push_signer:55',
      ]);
    },
  );
}
