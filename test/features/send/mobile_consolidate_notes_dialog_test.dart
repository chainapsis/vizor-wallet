@Tags(['mobile'])
library;

import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart' show MaterialApp, Scaffold;
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:zcash_wallet/src/core/navigation/mobile_page.dart';
import 'package:zcash_wallet/src/core/navigation/mobile_routes.dart';
import 'package:zcash_wallet/src/core/l10n/app_language.dart';
import 'package:zcash_wallet/src/core/l10n/l10n.dart';
import 'package:zcash_wallet/src/core/l10n/locale_typography.dart';
import 'package:zcash_wallet/src/core/layout/app_form_factor.dart';
import 'package:zcash_wallet/src/core/layout/mobile/app_mobile_sheet.dart';
import 'package:zcash_wallet/src/core/theme/app_theme.dart';
import 'package:zcash_wallet/src/core/widgets/app_button.dart';
import 'package:zcash_wallet/src/core/widgets/mobile/mobile_surface_card.dart';
import 'package:zcash_wallet/src/features/keystone/widgets/mobile_keystone_pczt_signing_flow.dart';
import 'package:zcash_wallet/src/features/send/services/note_consolidation_service.dart';
import 'package:zcash_wallet/src/features/send/widgets/consolidate_notes_dialog.dart';
import 'package:zcash_wallet/src/providers/account_models.dart';
import 'package:zcash_wallet/src/rust/api/sync.dart' as rust_sync;

import '../../support/app_test_fonts.dart';

void main() {
  setUpAll(loadAppTestFonts);

  for (final locale in appSupportedLocales()) {
    testWidgets(
      'transaction limit title fits the single-line header on a small phone ($locale)',
      (tester) async {
        tester.view.physicalSize = const Size(320, 640);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);

        await tester.pumpWidget(
          ProviderScope(
            child: AppTheme(
              data: AppThemeData.dark,
              child: MaterialApp(
                locale: locale,
                supportedLocales: appSupportedLocales(),
                localizationsDelegates: appLocalizationsDelegates,
                builder: (_, child) => LocaleTypography(child: child!),
                home: const Scaffold(),
              ),
            ),
          ),
        );
        final context = tester.element(find.byType(Scaffold));
        final title = context.l10n.sendConsolidateTitleTooLarge;
        final result = showConsolidateNotesModal(
          context: context,
          accountUuid: 'acct-mobile',
          limitInfo: const TxLimitExceededInfo(
            actionsRequired: 70,
            actionsMax: 64,
            bytesEstimated: 224000,
            bytesMax: 240000,
            consolidatable: false,
            message: 'This transaction requires 70 shielded actions.',
          ),
        );
        await tester.pumpAndSettle();
        final header = tester.renderObject<RenderParagraph>(find.text(title));
        expect(header.didExceedMaxLines, isFalse);
        await tester.tap(find.byKey(const ValueKey('consolidate_close_button')));
        await tester.pumpAndSettle();
        expect(await result, ConsolidateNotesModalOutcome.cancelled);
      },
    );

    testWidgets(
      'optional NU9 review fits a small phone and Cancel does not sign ($locale)',
      (tester) async {
        tester.view.physicalSize = const Size(320, 640);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        ConsolidateNotesModalOutcome? outcome;
        final service = NoteConsolidationService(
          loadNu9Preparation: ({required accountUuid}) async =>
              Nu9PreparationQuote(
                status: rust_sync.NoteConsolidationStatus(
                  spendableNoteCount: 21,
                  orchardSpendableNoteCount: 0,
                  ironwoodSpendableNoteCount: 21,
                  txActionsCountMax: 32,
                  targetNotesMax: 10,
                  maxInputsPerBatch: 16,
                  batchesNeededCount: 1,
                  notesToConsolidateCount: 12,
                  estimatedTotalFeeZatoshi: BigInt.from(60000),
                  canConsolidate: true,
                  poolName: 'ironwood',
                ),
                approvals: const ['only'],
              ),
          loadStatus: ({required accountUuid, requiredActionReduction}) =>
              throw UnimplementedError(),
          proposeBatch: ({
            required accountUuid,
            required sendFlowId,
            priorPendingOutputsCount = 0,
            targetNotesMax,
            nu9Approval,
          }) => throw UnimplementedError(),
          executeSoftwareBatch: ({
            required accountUuid,
            priorPendingOutputsCount = 0,
            targetNotesMax,
            nu9Approval,
          }) => throw UnimplementedError(),
          loadOwnUnifiedAddress: ({required accountUuid}) =>
              throw UnimplementedError(),
          refreshAfterSend: () async {},
        );
        await tester.pumpWidget(
          ProviderScope(
            child: AppTheme(
              data: AppThemeData.dark,
              child: MaterialApp(
                locale: locale,
                supportedLocales: appSupportedLocales(),
                localizationsDelegates: appLocalizationsDelegates,
                builder: (_, child) => LocaleTypography(child: child!),
                home: Scaffold(
                  body: Builder(
                    builder: (context) => AppButton(
                      onPressed: () async {
                        outcome = await showConsolidateNotesModal(
                          context: context,
                          accountUuid: 'acct-mobile',
                          limitInfo: null,
                          service: service,
                          hardwareSignerKind: HardwareSignerKind.vault,
                        );
                      },
                      child: const Text('Open'),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.tap(find.text('Open'));
        await tester.pumpAndSettle();
        if (locale.languageCode == 'en') {
          expect(find.text('21 notes'), findsOneWidget);
          expect(find.text('10 notes'), findsOneWidget);
          expect(find.text('Estimated total fee'), findsOneWidget);
          expect(find.text('Review Vizor Vault transaction'), findsOneWidget);
        }
        final review = find.byKey(const ValueKey('consolidate_confirm_button'));
        final cancel = find.byKey(const ValueKey('consolidate_cancel_button'));
        expect(review.hitTestable(), findsOneWidget);
        expect(cancel.hitTestable(), findsOneWidget);
        await tester.tap(cancel);
        await tester.pumpAndSettle();
        expect(outcome, ConsolidateNotesModalOutcome.cancelled);
      },
    );
  }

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
        proposeBatch: ({required accountUuid, required sendFlowId, int priorPendingOutputsCount = 0, int? targetNotesMax, nu9Approval}) =>
            throw UnimplementedError(),
        executeSoftwareBatch: ({required accountUuid, int priorPendingOutputsCount = 0, int? targetNotesMax, nu9Approval}) async =>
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
      expect(
        find.text(
          'This payment requires spending more notes at once than one '
          'transaction allows. Consolidate your notes first, then return to send.',
        ),
        findsOneWidget,
      );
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
    'mobile Ledger handoff dismisses root sheet before pushing signing route',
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
        proposeBatch: ({required accountUuid, required sendFlowId, int priorPendingOutputsCount = 0, int? targetNotesMax, nu9Approval}) async =>
            rust_sync.ConsolidationBatchProposalResult(
              proposalId: BigInt.from(55), poolName: 'ironwood', inputsCount: 16,
              outputZatoshi: BigInt.from(1000000), feeZatoshi: BigInt.from(80000),
              remainingSpendableNoteCount: 40, needsMoreBatches: true,
              needsMoreAfterConfirmation: false,
            ),
        executeSoftwareBatch: ({required accountUuid, int priorPendingOutputsCount = 0, int? targetNotesMax, nu9Approval}) =>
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
                          hardwareSignerKind: HardwareSignerKind.ledger,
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

      final hwGuidance = tester.widget<Text>(
        find.text('Your Ledger signs one transaction at a time.'),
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

  for (final action in ['cancel', 'back', 'retry', 'abandon', 'cancelPreparing', 'stale', 'wide']) {
    testWidgets(
      'mobile Keystone batch signing handles $action',
      (tester) async {
        expect(kAppFormFactor, AppFormFactor.mobile);
        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);
        final discarded = <String>[];
        final proved = <String>[];
        ConsolidateNotesModalOutcome? outcome;
        final prepare = Completer<void>();
        final balanceRefresh = Completer<void>();
        final submitted = <List<int>>[];
        if (action != 'cancelPreparing') prepare.complete();
        final service = NoteConsolidationService(
          loadStatus: ({required accountUuid, int? requiredActionReduction}) async =>
              rust_sync.NoteConsolidationStatus(
                spendableNoteCount: 80, orchardSpendableNoteCount: 80, ironwoodSpendableNoteCount: 0,
                txActionsCountMax: 32, targetNotesMax: 32, maxInputsPerBatch: 16,
                batchesNeededCount: 2, notesToConsolidateCount: 32,
                estimatedTotalFeeZatoshi: BigInt.from(160000), canConsolidate: true, poolName: 'orchard',
              ),
          proposeBatch: ({required accountUuid, required sendFlowId, int priorPendingOutputsCount = 0, int? targetNotesMax, nu9Approval}) =>
              throw UnimplementedError(),
          executeSoftwareBatch: ({required accountUuid, int priorPendingOutputsCount = 0, int? targetNotesMax, nu9Approval}) =>
              throw UnimplementedError(),
          loadOwnUnifiedAddress: ({required accountUuid}) async => 'u1own',
          refreshAfterSend: () async {},
          prepareKeystoneRound: ({required accountUuid, priorPendingOutputsCount = 0, targetNotesMax, nu9Approval}) async {
            await prepare.future;
            return rust_sync.KeystoneConsolidationRoundResult(
                requestId: 'req-mob-1',
                poolName: 'orchard',
                batchCount: 2,
                totalInputsCount: 32,
                totalOutputZatoshi: BigInt.from(2000000),
                totalFeeZatoshi: BigInt.from(160000),
                remainingSpendableNoteCount: action == 'stale' ? 49 : 48,
                needsMoreRounds: false,
                urParts: const ['UR:ZCASH-SIGN-BATCH/MOBILE'],
                messages: const [],
              );
          },
          completeKeystoneRound: ({required accountUuid, required requestId, required responseCbor}) async {
            expectSync(requestId, 'req-mob-1');
            submitted.add(responseCbor);
            final retry = submitted.length == 1;
            return rust_sync.KeystoneConsolidationCompleteResult(
              txids: retry ? const [] : const ['tx1', 'tx2'],
              status: retry ? 'retryable' : 'broadcasted',
              broadcastedCount: retry ? 0 : 2,
              totalCount: 2,
              inputsConsolidatedCount: retry ? 0 : 32,
              remainingSpendableNoteCount: 48,
              needsMoreRounds: false,
              needsMoreAfterConfirmation: false,
            );
          },
          proveKeystoneRound: ({required requestId}) async => proved.add(requestId),
          discardKeystoneRound: ({required accountUuid, required requestId}) async {
            expect(accountUuid, 'acct-ks');
            discarded.add(requestId);
            if (action == 'cancel') await balanceRefresh.future;
            if (action == 'stale' && discarded.length == 1) {
              throw StateError('busy');
            }
          },
        );

        final router = GoRouter(
          routes: buildMobileRoutes(
            entryRoutes: [
              GoRoute(
                path: '/',
                builder: (context, state) => Scaffold(
                  body: Builder(
                    builder: (context) => Center(
                      child: AppButton(
                        key: const ValueKey('open_keystone_sheet'),
                        onPressed: () async {
                          outcome = await showConsolidateNotesModal(
                            context: context,
                            accountUuid: 'acct-ks',
                            limitInfo: const TxLimitExceededInfo(
                              actionsRequired: 80,
                              actionsMax: 32,
                              bytesEstimated: 255300,
                              bytesMax: 240000,
                              consolidatable: true,
                              message: 'Too many notes.',
                            ),
                            hardwareSignerKind: HardwareSignerKind.keystone,
                            service: service,
                          );
                        },
                        child: const Text('Open'),
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        );
        addTearDown(router.dispose);
        await tester.pumpWidget(
          ProviderScope(
            child: AppTheme(
              data: AppThemeData.dark,
              child: MaterialApp.router(
                localizationsDelegates: appLocalizationsDelegates,
                routerConfig: router,
              ),
            ),
          ),
        );

        await tester.tap(find.byKey(const ValueKey('open_keystone_sheet')));
        await tester.pumpAndSettle();
        final ksGuidance = tester.widget<Text>(
          find.text('Keystone can sign multiple consolidation transactions in one QR scan.'),
        );
        expect(ksGuidance.style?.fontSize, greaterThanOrEqualTo(16));

        await tester.tap(find.byKey(const ValueKey('consolidate_confirm_button')));
        if (action == 'stale') {
          await tester.pumpAndSettle();
          expect(outcome, isNull);
          expect(proved, isEmpty);
          expect(discarded, ['req-mob-1']);
          expect(find.text('Could not finish cancellation. Try again.'), findsOneWidget);
          await tester.tap(find.text('Retry'));
          await tester.pumpAndSettle();
          expect(discarded, ['req-mob-1', 'req-mob-1']);
          expect(outcome, ConsolidateNotesModalOutcome.requote);
          return;
        }
        if (action == 'cancelPreparing') {
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 500));
          await tester.tap(find.byKey(const ValueKey('consolidate_keystone_sign_cancel')));
          await tester.pump();
          // Preparation finishes while the signing page is still animating out.
          await tester.pump(const Duration(milliseconds: 80));
          expect(find.byKey(const ValueKey('consolidate_confirm_button')), findsNothing);
          prepare.complete();
          await tester.pumpAndSettle();
          expect(outcome, isNull);
          expect(find.byKey(const ValueKey('consolidate_confirm_button')), findsOneWidget);
          expect(proved, isEmpty);
        } else {
          await tester.pumpAndSettle();
          final finder = find.byType(MobileKeystonePcztSigningFlow);
          final flow = tester.widget<MobileKeystonePcztSigningFlow>(finder);
          expect(flow.expectedSignedUrType, 'zcash-batch-sig-result');
          expect(proved, ['req-mob-1']);
          final route = ModalRoute.of(tester.element(finder))!;
          expect(route, isA<MobilePageRoute>());
          expect(route.isCurrent, isTrue);
          if (action == 'wide') {
            tester.view.physicalSize = const Size(1100, 780);
            await tester.pumpAndSettle();
            expect(tester.getSize(finder).width, 440);
            expect(proved, ['req-mob-1']);
            await tester.binding.handlePopRoute();
          } else if (action == 'back') {
            await tester.binding.handlePopRoute();
          } else if (action == 'cancel') {
            await tester.tap(find.byKey(const ValueKey('consolidate_keystone_sign_cancel')));
            await tester.pump();
            await tester.pump(const Duration(milliseconds: 500));
            expect(find.byType(MobileKeystonePcztSigningFlow), findsNothing);
            expect(discarded, ['req-mob-1']);
            final confirm = find.byKey(const ValueKey('consolidate_confirm_button'));
            expect(confirm, findsNothing);
            balanceRefresh.complete();
            await tester.pumpAndSettle();
            expect(confirm, findsOneWidget);
          } else {
            final element = tester.element(finder);
            final bytes = Uint8List.fromList([1, 2, 3]);
            final signing = flow.onSigned(element, element as WidgetRef, const [], bytes);
            await tester.pumpAndSettle();
            expect(submitted, [same(bytes)]);
            await tester.tap(find.byKey(ValueKey('consolidation_$action')));
            await tester.pumpAndSettle();
            await signing;
            expect(submitted, [same(bytes), if (action == 'retry') same(bytes)]);
            expect(proved, ['req-mob-1']);
          }
          await tester.pumpAndSettle();
        }
        expect(find.byType(MobileKeystonePcztSigningFlow), findsNothing);
        expect(discarded, [if (action != 'retry') 'req-mob-1']);
      },
    );
  }
}
