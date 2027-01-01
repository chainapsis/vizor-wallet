import 'package:zcash_wallet/src/core/zcash/block_spacing.dart';
import 'package:zcash_wallet/src/core/zcash/spendable_wait.dart';
import 'package:zcash_wallet/src/core/navigation/incoming_link_entry_policy.dart';
import 'dart:async';
import 'package:zcash_wallet/src/app_bootstrap.dart';
import 'package:zcash_wallet/src/core/config/rpc_endpoint_config.dart';
import 'package:zcash_wallet/src/features/payment_links/providers/gift_card_check_progress_provider.dart';
import 'package:zcash_wallet/src/rust/api/sync.dart' as rust_sync;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:zcash_wallet/src/core/theme/app_theme.dart';
import 'package:zcash_wallet/src/core/widgets/app_back_link.dart';
import 'package:zcash_wallet/src/core/widgets/app_button.dart';
import 'package:zcash_wallet/src/core/widgets/app_icon.dart';
import 'package:zcash_wallet/src/core/widgets/app_modal_card.dart';
import 'package:zcash_wallet/src/features/airgapped_signing/widgets/airgapped_signing_modal.dart';
import 'package:zcash_wallet/src/features/payment_links/models/vizor_payment_link.dart';
import 'package:zcash_wallet/src/features/payment_links/providers/payment_link_cards_provider.dart';
import 'package:zcash_wallet/src/features/payment_links/providers/payment_link_intake_provider.dart';
import 'package:zcash_wallet/src/features/payment_links/providers/payment_link_claim_coordinator_provider.dart';
import 'package:zcash_wallet/src/features/payment_links/services/payment_link_hardware_signing_service.dart';
import 'package:zcash_wallet/src/features/payment_links/services/payment_link_received_store.dart';
import 'package:zcash_wallet/src/features/payment_links/services/payment_link_recovery_store.dart';
import 'package:zcash_wallet/src/features/payment_links/services/payment_link_service.dart';
import 'package:zcash_wallet/src/features/payment_links/widgets/payment_link_archive_header.dart';
import 'package:zcash_wallet/src/features/payment_links/widgets/payment_link_card_flip.dart';
import 'package:zcash_wallet/src/features/payment_links/widgets/payment_link_card_selector.dart';
import 'package:zcash_wallet/src/features/payment_links/widgets/payment_link_card_selector_rail.dart';
import 'package:zcash_wallet/src/features/payment_links/widgets/payment_link_batch_detail_desktop_view.dart';
import 'package:zcash_wallet/src/features/payment_links/widgets/payment_link_confetti.dart';
import 'package:zcash_wallet/src/features/payment_links/widgets/payment_link_gift_card.dart';
import 'package:zcash_wallet/src/features/payment_links/widgets/payment_link_qr_share_card.dart';
import 'package:zcash_wallet/src/providers/privacy_mode_provider.dart';
import 'package:zcash_wallet/src/providers/sync_provider.dart';
import 'package:zcash_wallet/src/providers/zec_price_change_provider.dart';

import '../../fakes/fake_sync_notifier.dart';
import '../../support/gift_card_privacy_checks.dart';
import '../../support/gift_card_entry_checks.dart';
import '../../support/gift_card_local_group_checks.dart';
import '../../support/gift_card_claim_checking_checks.dart';
import '../../support/leading_decimal_input.dart';
import '../../support/payment_links_screen_support.dart';
import 'package:zcash_wallet/src/core/zcash/network_upgrade_hold.dart';
import 'package:zcash_wallet/src/providers/network_upgrade_window_provider.dart';
import '../../support/test_l10n.dart';

Future<void> _selectRuby(WidgetTester tester) async {
  final rail = tester.widget<PaymentLinkCardSelectorRail>(
    find.byType(PaymentLinkCardSelectorRail),
  );
  final ruby = find.byKey(const ValueKey('payment_link_card_selector_ruby'));
  final target = rail.artworks.indexOf(PaymentLinkCardArtwork.ruby);
  await tester.scrollUntilVisible(
    ruby,
    rail.artworks.indexOf(rail.selected!) > target ? -100 : 100,
    scrollable: find.descendant(
      of: find.byType(PaymentLinkCardSelectorRail),
      matching: find.byType(Scrollable),
    ),
  );
  await Scrollable.ensureVisible(tester.element(ruby), alignment: 0.5);
  await tester.pumpAndSettle();
  await tester.tap(ruby);
  await tester.pumpAndSettle();
}

void main() {
  for (final custom in [false, true]) {
    testWidgets(
      'Review prefetch follows public versus Custom policy (custom=$custom)',
      (tester) async {
        var reads = 0;
        final base = paymentLinksBootstrap;
        await pumpPaymentLinksScreen(
          tester,
          bootstrap: AppBootstrapState(
            initialLocation: base.initialLocation,
            initialAccountState: base.initialAccountState,
            initialSyncSnapshot: base.initialSyncSnapshot,
            network: base.network,
            rpcEndpointConfig: custom
                ? const RpcEndpointConfig(
                    networkName: 'main',
                    lightwalletdUrl: 'https://us.zec.stardust.rest:443',
                    presetId: kCustomRpcEndpointPresetId,
                  )
                : base.rpcEndpointConfig,
            themeMode: base.themeMode,
            privacyModeEnabled: base.privacyModeEnabled,
            isPasswordConfigured: base.isPasswordConfigured,
            isUnlocked: base.isUnlocked,
            passwordRotationRecoveryFailed: base.passwordRotationRecoveryFailed,
          ),
          fundingBirthday: () async {
            reads++;
            return 3620254;
          },
        );
        await _reviewSingleCardForFeeTransition(tester);
        expect(reads, custom ? 0 : 1);
      },
    );
  }
  registerGiftCardEntryChecks(mobile: false);
  registerGiftCardLocalGroupChecks(mobile: false);
  for (final notifyDisplay in [true, false]) {
    testWidgets(
      'stale single card quote recovers after funding fails (epoch=$notifyDisplay)',
      (tester) async {
        SyncState at(int tip) => SyncState(
          accountUuid: 'account-1',
          hasAccountScopedData: true,
          isSyncComplete: true,
          chainTipHeight: tip,
          scannedHeight: tip,
          spendableBalance: BigInt.from(14223000000),
        );
        final sync = FakeSyncNotifier(at(998));
        final operations = _FeeTransitionCardOperations();
        await pumpPaymentLinksScreen(
          tester,
          operations: operations,
          syncNotifier: sync,
          feeSchedule: const BlockSpacing(
            preNu7BlockSeconds: 75,
            nu7BlockSeconds: 25,
            nu7ActivationHeight: 1000,
          ),
        );
        await _reviewSingleCardForFeeTransition(tester);
        final oldQuotes = operations.quotedAccounts.length;
        await tester.tap(find.text('Create card'));
        await tester.pump();
        expect(operations.attempts, 1);
        operations.nu7 = true;
        if (notifyDisplay) sync.emit(at(999));
        await tester.pump(const Duration(milliseconds: 500));
        expect(operations.quotedAccounts.length, oldQuotes);
        operations.firstFunding.complete();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 500));
        await tester.pump(const Duration(milliseconds: 500));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('payment_link_amount_editor')),
          findsOneWidget,
        );
        expect(operations.quotedAccounts.length, oldQuotes + 1);
        expect(operations.createdAmounts, isEmpty);
        expect(operations.attempts, 1); // Requoting never sends automatically.
        final amount = tester.widget<EditableText>(
          find.byKey(const ValueKey('payment_link_amount_editor')),
        );
        expect(amount.controller.text, '1');
        await tester.tap(
          find.byKey(const ValueKey('payment_link_amount_continue_button')),
        );
        await tester.pumpAndSettle();
        expect(
          tester
              .widget<TextField>(
                find.byKey(const ValueKey('payment_link_message_editor')),
              )
              .controller!
              .text,
          'Keep this message',
        );
        await tester.tap(find.text('Review & confirm'));
        await tester.pumpAndSettle();
        expect(find.text('1.00004 ZEC'), findsOneWidget);
        await tester.tap(find.text('Create card'));
        await tester.pumpAndSettle();
        expect(operations.attempts, 2);
        expect(operations.createdAmounts, [BigInt.from(100000000)]);
        expect(
          operations.acceptedQuote!.claimFeeReserveZatoshi,
          BigInt.from(2000),
        );
      },
    );
  }

  testWidgets(
    'fee change while accepted funding metadata is unsaved keeps save retry',
    (tester) async {
      SyncState at(int tip) => SyncState(
        accountUuid: 'account-1',
        hasAccountScopedData: true,
        isSyncComplete: true,
        chainTipHeight: tip,
        scannedHeight: tip,
        spendableBalance: BigInt.from(14223000000),
      );
      final sync = FakeSyncNotifier(at(998));
      final gate = Completer<void>();
      final operations = FakePaymentLinkOperations(
        createFundedLinkGate: gate,
        fundingMetadataSavedOnCreate: false,
      );
      await pumpPaymentLinksScreen(
        tester,
        operations: operations,
        syncNotifier: sync,
        feeSchedule: const BlockSpacing(
          preNu7BlockSeconds: 75,
          nu7BlockSeconds: 25,
          nu7ActivationHeight: 1000,
        ),
      );
      await _reviewSingleCardForFeeTransition(tester);
      final quotes = operations.quotedAccounts.length;
      await tester.tap(find.text('Create card'));
      await tester.pump();
      sync.emit(at(999));
      await tester.pump();
      gate.complete();
      await tester.pumpAndSettle();
      expect(operations.quotedAccounts.length, quotes);
      expect(operations.createdAmounts.length, 1);
      expect(
        find.byKey(const ValueKey('payment_link_amount_editor')),
        findsNothing,
      );
      // The review action retries metadata only, not funding or a new quote.
      await tester.tap(find.text('Try saving again'));
      await tester.pumpAndSettle();
      expect(operations.fundingMetadataRetries, 1);
      expect(operations.createdAmounts.length, 1);
      expect(operations.quotedAccounts.length, quotes);
    },
  );

  testWidgets('NU7 target boundary refreshes single and Max card quotes', (
    tester,
  ) async {
    SyncState at(int tip) => SyncState(
      accountUuid: 'account-1',
      hasAccountScopedData: true,
      isSyncComplete: true,
      chainTipHeight: tip,
      scannedHeight: tip,
      spendableBalance: BigInt.from(14223000000),
    );
    final sync = FakeSyncNotifier(at(998));
    final operations = FakePaymentLinkOperations();
    await pumpPaymentLinksScreen(
      tester,
      operations: operations,
      syncNotifier: sync,
      feeSchedule: const BlockSpacing(
        preNu7BlockSeconds: 75,
        nu7BlockSeconds: 25,
        nu7ActivationHeight: 1000,
      ),
    );
    await tester.tap(find.text('Create new card'));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey('payment_link_amount_editor')),
      '1',
    );
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pumpAndSettle();
    final quotes = operations.quotedAccounts.length;
    final maxQuotes = operations.maxQuotedAccounts.length;
    sync.emit(at(999));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pumpAndSettle();
    expect(operations.quotedAccounts.length, quotes + 1);
    expect(operations.maxQuotedAccounts.length, maxQuotes + 1);
    sync.emit(at(1000));
    await tester.pumpAndSettle();
    expect(operations.quotedAccounts.length, quotes + 1);
    sync.emit(at(998));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pumpAndSettle();
    expect(operations.quotedAccounts.length, quotes + 2);
  });

  testWidgets('NU7 target boundary refreshes an unsubmitted group quote', (
    tester,
  ) async {
    SyncState at(int tip) => SyncState(
      accountUuid: 'account-1',
      hasAccountScopedData: true,
      isSyncComplete: true,
      chainTipHeight: tip,
      scannedHeight: tip,
      spendableBalance: BigInt.from(14223000000),
    );
    final sync = FakeSyncNotifier(at(998));
    final operations = FakePaymentLinkOperations();
    final batch = _FakeDesktopBatchOperations(operations);
    await pumpPaymentLinksScreen(
      tester,
      operations: operations,
      batchOperations: batch,
      syncNotifier: sync,
      feeSchedule: const BlockSpacing(
        preNu7BlockSeconds: 75,
        nu7BlockSeconds: 25,
        nu7ActivationHeight: 1000,
      ),
    );
    await _reviewTwoCards(tester);
    final count = batch.preparedCounts.length;
    sync.emit(at(999));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pumpAndSettle();
    expect(batch.preparedCounts.length, count + 1);
    expect(find.text('Review 2 cards'), findsOneWidget);
  });

  testWidgets(
    'leaving a desktop preview prevents its interrupted check reopening',
    (tester) async {
      final gate = Completer<void>();
      final operations = _InterruptedPreviewOperations(gate);
      await pumpPaymentLinksScreen(
        tester,
        operations: operations,
        clipboard: FakePaymentLinkClipboard(
          text: incomingLink.toUri().toString(),
        ),
      );
      await tester.tap(find.text('Redeem a card'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Paste card link'));
      await tester.pump();
      final container = ProviderScope.containerOf(
        tester.element(find.byType(MaterialApp).first),
      );
      final coordinator = container.read(paymentLinkClaimCoordinatorProvider);
      coordinator.pauseForLifecycle();
      await tester.tap(find.text('My Cards'));
      await tester.pumpAndSettle();
      coordinator.resumeForLifecycle();
      gate.complete();
      await tester.pumpAndSettle();
      expect(operations.allowLongSyncCalls, hasLength(1));
      expect(find.text('Redeem a card'), findsOneWidget);
      expect(find.text('You’ve received\na gift card!'), findsNothing);
    },
  );
  registerGiftCardPrivacyChecks(mobile: false);
  registerGiftCardClaimCheckingChecks(mobile: false);
  testWidgets(
    'shows the discovered gift on a waiting surface until the claim is prepared',
    (tester) async {
      final gate = Completer<void>();
      final operations = FakePaymentLinkOperations(
        prepareClaimGates: {1: gate},
      );
      await pumpPaymentLinksScreen(
        tester,
        operations: operations,
        clipboard: FakePaymentLinkClipboard(
          text: incomingLink.toUri().toString(),
        ),
      );
      await tester.tap(find.text('Redeem a card'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Paste card link'));
      await tester.pump();
      final container = ProviderScope.containerOf(
        tester.element(find.byType(MaterialApp).first),
      );
      container
          .read(giftCardCheckProgressProvider.notifier)
          .update(
            incomingLink,
            rust_sync.ApiGiftCardCheckProgress(
              phase: 'checking',
              completed: BigInt.from(50),
              total: BigInt.from(100),
              fundingHeight: incomingLink.birthdayHeight + 1,
              checkedHeight: incomingLink.birthdayHeight + 50,
              totalZatoshi: incomingLink.amountZatoshi + BigInt.from(10000),
              unspentZatoshi: incomingLink.amountZatoshi + BigInt.from(10000),
              complete: false,
            ),
          );
      await tester.pump();
      expect(find.text('Checking the gift… 50%'), findsOneWidget);
      expect(find.text('Checking your\ngift card'), findsOneWidget);
      expect(find.text('Claim the gift card'), findsNothing);
      expect(find.byType(PaymentLinkConfetti), findsNothing);
      expect(
        find.ancestor(
          of: find.text('Checking the gift… 50%'),
          matching: find.byType(AppButton),
        ),
        findsNothing,
      );
      expect(find.byType(PaymentLinkGiftCard), findsWidgets);
      container
          .read(giftCardCheckProgressProvider.notifier)
          .update(
            incomingLink,
            rust_sync.ApiGiftCardCheckProgress(
              phase: 'checking',
              completed: BigInt.from(100),
              total: BigInt.from(100),
              fundingHeight: incomingLink.birthdayHeight + 1,
              checkedHeight: incomingLink.birthdayHeight + 100,
              totalZatoshi: incomingLink.amountZatoshi + BigInt.from(10000),
              unspentZatoshi: incomingLink.amountZatoshi + BigInt.from(10000),
              complete: true,
            ),
          );
      await tester.pump();
      expect(find.text('Checking the gift… 100%'), findsOneWidget);
      expect(find.text('Claim the gift card'), findsNothing);
      gate.complete();
      container
          .read(giftCardCheckProgressProvider.notifier)
          .clear(incomingLink);
      await tester.pumpAndSettle();
      expect(find.text('Claim the gift card'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'gift amount normalizes leading separators and preserves precision',
    (tester) async {
      await pumpPaymentLinksScreen(tester);
      await tester.tap(find.text('Create new card'));
      await tester.pumpAndSettle();
      final field = find.byKey(const ValueKey('payment_link_amount_editor'));
      await expectLeadingDecimalInput(
        tester,
        field,
        onIncompleteAmount: () {
          expect(
            tester
                .widget<AppButton>(
                  find.byKey(
                    const ValueKey('payment_link_amount_continue_button'),
                  ),
                )
                .onPressed,
            isNull,
          );
        },
      );
      await tester.enterText(field, ',12345678');
      await tester.pumpAndSettle();
      final editable = find.descendant(
        of: field,
        matching: find.byType(EditableText),
        matchRoot: true,
      );
      final controller = tester.widget<EditableText>(editable).controller;
      expect(controller.text, '0.12345678');
      await tester.enterText(field, '0.123456789');
      await tester.pumpAndSettle();
      expect(controller.text, '0.12345678');
    },
  );

  testWidgets('copying an older card preserves creation order after reload', (
    tester,
  ) async {
    final older = PaymentLinkRecoveryRecord(
      link: otherAccountLink,
      sourceAccountUuid: 'account-1',
      claimFeeReserveZatoshi: BigInt.from(10000),
      state: PaymentLinkRecoveryState.funded,
      updatedAt: DateTime.utc(2026, 8, 5),
      fundingTxids: 'funding-txid-2',
    );
    final operations = FakePaymentLinkOperations(
      records: [older, fundedRecovery],
    );
    final clipboard = FakePaymentLinkClipboard();
    await pumpPaymentLinksScreen(
      tester,
      operations: operations,
      clipboard: clipboard,
    );
    await tester.pumpAndSettle();
    final newestRow = find.byKey(
      ValueKey('payment_link_recovery_${incomingLink.address}'),
    );
    final olderRow = find.byKey(
      ValueKey('payment_link_recovery_${otherAccountLink.address}'),
    );
    final originalPositions = [
      tester.getTopLeft(newestRow),
      tester.getTopLeft(olderRow),
    ];
    expect(originalPositions.first.dy, lessThan(originalPositions.last.dy));

    await tester.tap(
      find.descendant(
        of: olderRow,
        matching: find.byKey(const ValueKey('payment_link_card_copy_action')),
      ),
    );
    await tester.pumpAndSettle();
    expect(clipboard.copiedSecrets, [otherAccountLink.toShareUri().toString()]);
    expect(
      operations.records.first.updatedAt.isAfter(fundedRecovery.updatedAt),
      isTrue,
    );
    expect([
      tester.getTopLeft(newestRow),
      tester.getTopLeft(olderRow),
    ], originalPositions);
    final reloaded = await loadPaymentLinkCardsSnapshot(operations);
    expect(reloaded.created.map((record) => record.link.address), [
      incomingLink.address,
      otherAccountLink.address,
    ]);
    expect(tester.takeException(), isNull);
  });

  for (final saveAccepted in [true, false]) {
    testWidgets(
      'share buttons track their own pending action (save: $saveAccepted)',
      (tester) async {
        final copyGate = Completer<void>();
        final saveGate = Completer<bool>();
        final clipboard = FakePaymentLinkClipboard(copyCompleter: copyGate);
        final saver = FakePaymentLinkQrImageSaver(saveCompleter: saveGate);
        final operations = FakePaymentLinkOperations(records: [fundedRecovery]);
        await pumpPaymentLinksScreen(
          tester,
          operations: operations,
          clipboard: clipboard,
          qrImageSaver: saver,
        );
        await tester.tap(find.bySemanticsLabel('Show gift card QR code'));
        await tester.pumpAndSettle();
        final save = find.byKey(const ValueKey('payment_link_save_qr_button'));
        final copy = find.byKey(
          const ValueKey('payment_link_share_copy_button'),
        );
        await tester.tap(copy);
        await tester.pump();
        expect(find.text('Copying…'), findsOneWidget);
        expect(find.text('Saving…'), findsNothing);
        expect(tester.widget<AppButton>(save).onPressed, isNotNull);
        await tester.tap(save);
        await tester.pump();
        await tester.runAsync(() async {
          for (
            var attempt = 0;
            attempt < 50 && saver.savedImages.isEmpty;
            attempt++
          ) {
            await Future<void>.delayed(const Duration(milliseconds: 10));
          }
        });
        await tester.pump();
        expect(saver.savedImages, hasLength(1));
        expect(find.text('Saving…'), findsOneWidget);
        copyGate.complete();
        await tester.pumpAndSettle();
        expect(find.text('Copy link'), findsOneWidget);
        expect(find.text('Saving…'), findsOneWidget);
        expect(tester.widget<AppButton>(copy).onPressed, isNotNull);
        expect(tester.widget<AppButton>(save).onPressed, isNull);
        await tester.tap(save, warnIfMissed: false);
        await tester.pump();
        expect(saver.savedImages, hasLength(1));
        saveGate.complete(saveAccepted);
        await tester.pumpAndSettle();
        expect(find.text('Save QR code'), findsOneWidget);
        expect(find.text('Copy link'), findsOneWidget);
        expect(tester.widget<AppButton>(save).onPressed, isNotNull);
        expect(operations.sharedLinks, hasLength(saveAccepted ? 2 : 1));
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets('copying one card leaves other list icons unchanged', (
    tester,
  ) async {
    final gate = Completer<void>();
    final clipboard = FakePaymentLinkClipboard(copyCompleter: gate);
    final second = PaymentLinkRecoveryRecord(
      link: otherAccountLink,
      sourceAccountUuid: 'account-1',
      claimFeeReserveZatoshi: BigInt.from(10000),
      state: PaymentLinkRecoveryState.funded,
      updatedAt: DateTime.utc(2026, 8, 5),
      fundingTxids: 'funding-txid-2',
    );
    final operations = FakePaymentLinkOperations(
      records: [fundedRecovery, second],
    );
    await pumpPaymentLinksScreen(
      tester,
      operations: operations,
      clipboard: clipboard,
    );

    final copy = find.byKey(const ValueKey('payment_link_card_copy_action'));
    final qr = find.byKey(const ValueKey('payment_link_card_qr_action'));
    Color? iconColor(Finder action) => tester
        .widget<AppIcon>(
          find.descendant(of: action, matching: find.byType(AppIcon)).first,
        )
        .color;
    final qrColor = iconColor(qr.first);
    final otherCopyColor = iconColor(copy.last);
    await tester.tap(copy.first);
    await tester.pump();
    expect(clipboard.copiedSecrets, hasLength(1));
    expect(iconColor(qr.first), qrColor);
    expect(iconColor(qr.last), qrColor);
    expect(iconColor(copy.last), otherCopyColor);
    await tester.pump(const Duration(milliseconds: 60));
    expect(iconColor(qr.first), qrColor);
    expect(iconColor(copy.last), otherCopyColor);
    await tester.tap(copy.first, warnIfMissed: false);
    await tester.pump();
    expect(clipboard.copiedSecrets, hasLength(1));
    await tester.tap(copy.last);
    await tester.pump();
    expect(clipboard.copiedSecrets, hasLength(2));
    await tester.tap(qr.first);
    await tester.pumpAndSettle();
    expect(find.byType(PaymentLinkQrShareCard), findsOneWidget);
    gate.complete();
    await tester.pumpAndSettle();
    expect(operations.sharedLinks, hasLength(2));
    expect(tester.takeException(), isNull);
  });

  for (final settings in [
    (true, true, 100.0),
    (true, false, 100.0),
    (false, false, 100.0),
    (true, false, null),
  ]) {
    testWidgets(
      'completed card keeps saved fiat through waiting and sharing $settings',
      (tester) async {
        final source = _PendingCardPrice();
        source.result.complete(
          settings.$3 == null ? null : ZecMarketData(usdPrice: settings.$3!),
        );
        final operations = FakePaymentLinkOperations(
          fundingBroadcastAcceptedOnCreate: false,
          fundingConfirmationCount: 0,
        );
        final clipboard = FakePaymentLinkClipboard();
        await pumpPaymentLinksScreen(
          tester,
          operations: operations,
          clipboard: clipboard,
          marketDataSource: source,
          pricingEnabled: settings.$1,
        );
        await tester.tap(find.text('Create new card'));
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byKey(const ValueKey('payment_link_amount_editor')),
          '1.25',
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey('payment_link_amount_continue_button')),
        );
        await tester.pumpAndSettle();
        if (settings.$2) {
          await tester.tap(
            find.bySemanticsLabel('Start writing gift card message'),
          );
          await tester.pumpAndSettle();
          await tester.enterText(
            find.byKey(const ValueKey('payment_link_message_editor')),
            'For you',
          );
          await tester.pumpAndSettle();
        }
        await tester.tap(
          find.text(settings.$2 ? 'Review & confirm' : 'Skip message'),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('Create card'));
        await tester.pumpAndSettle();

        final hasFiat = settings.$1 && settings.$3 != null;
        void expectSavedFiat() {
          expect(
            find.text(r'$125.00'),
            hasFiat ? findsOneWidget : findsNothing,
          );
          expect(find.text('Fiat unavailable'), findsNothing);
          expect(
            find.byKey(const ValueKey('payment_link_fiat_loading_placeholder')),
            findsNothing,
          );
        }

        expectSavedFiat();
        expect(find.text('Copy link'), findsNothing);
        operations.fundingConfirmationCount = 1;
        await tester.pump(const Duration(seconds: 10));
        await tester.pumpAndSettle();
        expectSavedFiat();
        expect(find.text('Copy link'), findsOneWidget);
        if (settings.$2) {
          await tester.tap(find.bySemanticsLabel('Flip gift card'));
          await tester.pumpAndSettle();
          expect(find.text('For you'), findsOneWidget);
          await tester.tap(find.bySemanticsLabel('Flip gift card'));
          await tester.pumpAndSettle();
          expectSavedFiat();
        }
        await tester.pump(zecMarketDataRefreshInterval);
        await tester.pumpAndSettle();
        expectSavedFiat();
        expect(source.fetchCount, settings.$1 ? 1 : 0);
        await tester.tap(find.text('Copy link'));
        await tester.pumpAndSettle();
        expect(
          VizorPaymentLink.parse(
            clipboard.copiedSecrets.single,
          ).presentation?.fiatSnapshot?.amount,
          hasFiat ? 125 : null,
        );
        await tester.tap(find.text('Return home'));
        await tester.pumpAndSettle();
        await tester.tap(find.bySemanticsLabel('Show gift card QR code'));
        await tester.pumpAndSettle();
        final qr = tester.widget<PaymentLinkQrShareCard>(
          find.byType(PaymentLinkQrShareCard),
        );
        expect(
          VizorPaymentLink.parse(qr.qrData).presentation?.fiatSnapshot?.amount,
          hasFiat ? 125 : null,
        );
        expect(tester.takeException(), isNull);
      },
    );
  }

  for (final outcome in [
    (PaymentLinkAvailability.claimedElsewhere, 'Claimed elsewhere'),
    (PaymentLinkAvailability.noBalance, 'No balance'),
    (PaymentLinkAvailability.failed, 'Claim failed'),
  ]) {
    testWidgets('shows ${outcome.$2} inside the claim stage', (tester) async {
      final operations = FakePaymentLinkOperations(claimable: false)
        ..claimAvailability = outcome.$1;
      await pumpPaymentLinksScreen(
        tester,
        operations: operations,
        clipboard: FakePaymentLinkClipboard(
          text: incomingLink.toUri().toString(),
        ),
      );
      await tester.tap(find.text('Redeem a card'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Paste card link'));
      await tester.pumpAndSettle();

      expect(find.text('Redeem the Card'), findsOneWidget);
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('payment_link_claim_outcome_content')),
          matching: find.text(outcome.$2),
        ),
        findsOneWidget,
      );
      expect(find.text('Check status'), findsOneWidget);
      expect(operations.claimedLinks, isEmpty);
      expect(tester.takeException(), isNull);
    });
  }

  PaymentLinkReceivedRecord receivedIn(String accountUuid) =>
      PaymentLinkReceivedRecord.fromLink(incomingLink).copyWith(
        status: PaymentLinkReceivedStatus.received,
        claimLink: null,
        destinationAccountUuid: accountUuid,
        claimTxids: 'claim-tx',
        availability: PaymentLinkAvailability.available,
      );

  Future<void> pasteIncomingLink(WidgetTester tester) async {
    await tester.tap(find.text('Redeem a card'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Paste card link'));
    await tester.pumpAndSettle();
  }

  Finder outcomeText(String text) => find.descendant(
    of: find.byKey(const ValueKey('payment_link_claim_outcome_content')),
    matching: find.text(text),
  );

  for (final receiver in [
    ('account-2', 'Received', 'This gift card was already claimed to Savings.'),
    (
      'removed-account',
      'Claimed elsewhere',
      "This card was claimed in another wallet first. Your balance hasn't changed.",
    ),
  ]) {
    testWidgets('a card received in ${receiver.$1} is not offered again', (
      tester,
    ) async {
      final operations = FakePaymentLinkOperations(
        claimable: false,
        receivedRecords: [receivedIn(receiver.$1)],
        prepareClaimError: PaymentLinkAlreadyReceivedException(
          address: incomingLink.address,
          destinationAccountUuid: receiver.$1,
        ),
      );
      await pumpPaymentLinksScreen(
        tester,
        operations: operations,
        bootstrap: twoAccountBootstrap,
        clipboard: FakePaymentLinkClipboard(
          text: incomingLink.toUri().toString(),
        ),
      );
      // The receipt belongs to another account, so the list starts empty.
      await pasteIncomingLink(tester);

      expect(outcomeText(receiver.$2), findsOneWidget);
      expect(outcomeText(receiver.$3), findsOneWidget);
      expect(find.text('This gift card is ready to claim.'), findsNothing);
      expect(operations.preparedLinks, hasLength(1));
      expect(operations.claimedLinks, isEmpty);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('a received card outcome stays when Received reloads', (
    tester,
  ) async {
    final loadGate = Completer<void>();
    final operations = FakePaymentLinkOperations(
      claimable: false,
      receivedRecords: [receivedIn('account-2')],
      prepareClaimError: PaymentLinkAlreadyReceivedException(
        address: incomingLink.address,
        destinationAccountUuid: 'account-2',
      ),
      receivedLoadGate: loadGate,
    );
    await pumpPaymentLinksScreen(
      tester,
      operations: operations,
      bootstrap: twoAccountBootstrap,
      clipboard: FakePaymentLinkClipboard(
        text: incomingLink.toUri().toString(),
      ),
    );
    await pasteIncomingLink(tester);
    // The received record reaches the screen after the outcome opened.
    loadGate.complete();
    await tester.pumpAndSettle();

    expect(
      outcomeText('This gift card was already claimed to Savings.'),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('a card received in the active account shows its receipt', (
    tester,
  ) async {
    final operations = FakePaymentLinkOperations(
      claimable: false,
      receivedRecords: [receivedIn('account-1')],
      prepareClaimError: PaymentLinkAlreadyReceivedException(
        address: incomingLink.address,
        destinationAccountUuid: 'account-1',
      ),
    );
    await pumpPaymentLinksScreen(
      tester,
      operations: operations,
      bootstrap: twoAccountBootstrap,
    );
    ProviderScope.containerOf(tester.element(find.byType(MaterialApp)))
        .read(paymentLinkIntakeProvider.notifier)
        .receive(incomingLink.toUri().toString());
    await tester.pumpAndSettle();

    expect(
      find.text('This gift card was already claimed to Primary Vault.'),
      findsOneWidget,
    );
    expect(
      find.byKey(ValueKey('payment_link_received_${incomingLink.address}')),
      findsOneWidget,
    );
    expect(find.text('This gift card is ready to claim.'), findsNothing);
    expect(operations.claimedLinks, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a received record does not override an empty card check', (
    tester,
  ) async {
    final operations = FakePaymentLinkOperations(
      claimable: false,
      receivedRecords: [receivedIn('account-2')],
    );
    await pumpPaymentLinksScreen(
      tester,
      operations: operations,
      bootstrap: twoAccountBootstrap,
      clipboard: FakePaymentLinkClipboard(
        text: incomingLink.toUri().toString(),
      ),
    );
    await pasteIncomingLink(tester);

    expect(
      find.descendant(
        of: find.byKey(const ValueKey('payment_link_claim_outcome_content')),
        matching: find.text('No balance'),
      ),
      findsOneWidget,
    );
    expect(find.text('This gift card is ready to claim.'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a card claimed elsewhere is grouped and removed on confirm', (
    tester,
  ) async {
    final operations = FakePaymentLinkOperations(
      receivedRecords: [
        PaymentLinkReceivedRecord.fromLink(
          secondIncomingLink,
        ).copyWith(status: PaymentLinkReceivedStatus.received),
        PaymentLinkReceivedRecord.fromLink(
          incomingLink,
        ).copyWith(availability: PaymentLinkAvailability.claimedElsewhere),
      ],
    );
    await pumpPaymentLinksScreen(tester, operations: operations);
    await tester.tap(find.text('Received'));
    await tester.pumpAndSettle();

    final receivedRow = find.byKey(
      ValueKey('payment_link_received_${secondIncomingLink.address}'),
    );
    final lostRow = find.byKey(
      ValueKey('payment_link_received_${incomingLink.address}'),
    );
    final group = find.text('Claimed elsewhere');
    expect(group, findsOneWidget);
    expect(
      tester.getTopLeft(group).dy,
      greaterThan(tester.getTopLeft(receivedRow).dy),
    );
    expect(
      tester.getTopLeft(lostRow).dy,
      greaterThan(tester.getTopLeft(group).dy),
    );
    // The group names the state, so the row keeps the two-line layout and
    // only its artwork is dimmed.
    expect(tester.getSize(lostRow).height, tester.getSize(receivedRow).height);
    expect(
      find.descendant(
        of: lostRow,
        matching: find.byType(PaymentLinkDimmedArtwork),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: receivedRow,
        matching: find.byType(PaymentLinkDimmedArtwork),
      ),
      findsNothing,
    );
    expect(find.text('View card'), findsNothing);

    await tester.tap(find.text('Remove'));
    await tester.pumpAndSettle();
    expect(find.text('Remove this card?'), findsOneWidget);
    await tester.tap(
      find.byKey(const ValueKey('payment_link_remove_card_cancel_button')),
    );
    await tester.pumpAndSettle();
    expect(operations.removedReceivedAddresses, isEmpty);
    expect(lostRow, findsOneWidget);

    await tester.tap(find.text('Remove'));
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(const ValueKey('payment_link_remove_card_confirm_button')),
    );
    await tester.pumpAndSettle();
    expect(operations.removedReceivedAddresses, [incomingLink.address]);
    expect(group, findsNothing);
    expect(lostRow, findsNothing);
    expect(receivedRow, findsOneWidget);
    expect(operations.claimedLinks, isEmpty);
    expect(operations.preparedLinks, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a hidden card claimed elsewhere joins its group, not Archived', (
    tester,
  ) async {
    await pumpPaymentLinksScreen(
      tester,
      operations: FakePaymentLinkOperations(
        receivedRecords: [
          PaymentLinkReceivedRecord.fromLink(incomingLink).copyWith(
            availability: PaymentLinkAvailability.claimedElsewhere,
            archived: true,
          ),
        ],
      ),
    );
    await tester.tap(find.text('Received'));
    await tester.pumpAndSettle();

    expect(find.text('Claimed elsewhere'), findsOneWidget);
    expect(find.text('Remove'), findsOneWidget);
    expect(find.byType(PaymentLinkArchiveHeader), findsNothing);
    expect(find.text(testL10n.paymentLinkNoReceivedCardsText), findsNothing);
  });

  testWidgets('a refused removal shows the card as stored', (tester) async {
    final lost = PaymentLinkReceivedRecord.fromLink(
      incomingLink,
    ).copyWith(availability: PaymentLinkAvailability.claimedElsewhere);
    final operations = FakePaymentLinkOperations(receivedRecords: [lost]);
    await pumpPaymentLinksScreen(tester, operations: operations);
    await tester.tap(find.text('Received'));
    await tester.pumpAndSettle();

    // A later check found funds again, so the service refuses removal.
    operations
      ..refuseRemoval = true
      ..receivedRecords[0] = lost.copyWith(
        availability: PaymentLinkAvailability.noBalance,
      );
    await tester.tap(find.text('Remove'));
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(const ValueKey('payment_link_remove_card_confirm_button')),
    );
    await tester.pumpAndSettle();

    expect(find.text('Card could not be removed. Try again.'), findsOneWidget);
    expect(find.text('Claimed elsewhere'), findsNothing);
    expect(find.text('Remove'), findsNothing);
    expect(find.text('Check status'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('an unredeemed card can still be hidden and restored', (
    tester,
  ) async {
    final operations = FakePaymentLinkOperations(
      receivedRecords: [
        PaymentLinkReceivedRecord.fromLink(incomingLink).copyWith(
          availability: PaymentLinkAvailability.noBalance,
          archived: true,
        ),
      ],
    );
    await pumpPaymentLinksScreen(tester, operations: operations);
    await tester.tap(find.text('Received'));
    await tester.pumpAndSettle();
    expect(find.text('Remove'), findsNothing);
    final disclosure = find.byType(PaymentLinkArchiveHeader);
    expect(tester.getSize(disclosure).height, greaterThanOrEqualTo(48));
    expect(
      tester.widget<PaymentLinkArchiveHeader>(disclosure).expanded,
      isFalse,
    );
    await tester.tapAt(
      tester.getRect(disclosure).centerRight - const Offset(8, 0),
    );
    await tester.pumpAndSettle();
    expect(
      tester.widget<PaymentLinkArchiveHeader>(disclosure).expanded,
      isTrue,
    );
    await tester.tap(find.text('View card'));
    await tester.pumpAndSettle();
    expect(find.text('Remove card'), findsNothing);
    await tester.tap(find.text('Restore card'));
    await tester.pumpAndSettle();
    expect(operations.receivedRecords.single.archived, isFalse);
    expect(operations.removedReceivedAddresses, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'checking an uncertain claim explicitly disables retransmission',
    (tester) async {
      final operations = FakePaymentLinkOperations(
        receivedRecords: [
          PaymentLinkReceivedRecord.fromLink(incomingLink).copyWith(
            status: PaymentLinkReceivedStatus.receiving,
            availability: PaymentLinkAvailability.checking,
            destinationAccountUuid: 'account-1',
            claimTxids: 'pending',
          ),
        ],
      );
      await pumpPaymentLinksScreen(tester, operations: operations);
      await tester.tap(find.text('Received'));
      await tester.pump(const Duration(milliseconds: 300));
      await tester.tap(find.text('Check status'));
      await tester.pump(const Duration(milliseconds: 300));
      operations.inspectResubmitModes.clear();
      await tester.tap(find.text('Check status'));
      await tester.pump(const Duration(milliseconds: 300));
      expect(operations.inspectResubmitModes, contains(false));
      expect(operations.claimedLinks, isEmpty);
      expect(find.text('Hide card'), findsNothing);
    },
  );

  testWidgets('background receipt closes the obsolete checking outcome', (
    tester,
  ) async {
    final operations = FakePaymentLinkOperations(
      receivedRecords: [
        PaymentLinkReceivedRecord.fromLink(incomingLink).copyWith(
          status: PaymentLinkReceivedStatus.receiving,
          availability: PaymentLinkAvailability.checking,
          destinationAccountUuid: 'account-1',
          claimTxids: 'pending',
        ),
      ],
    );
    await pumpPaymentLinksScreen(tester, operations: operations);
    await tester.tap(find.text('Received'));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.text('Check status'));
    await tester.pump(const Duration(milliseconds: 300));
    expect(
      find.text('Your claim result is not confirmed yet. Check again shortly.'),
      findsOneWidget,
    );
    operations.receivedClaimStatuses[incomingLink.address] =
        PaymentLinkReceivedStatus.received;
    await tester.pump(const Duration(seconds: 11));
    await tester.pump(const Duration(milliseconds: 300));
    expect(
      find.text('Your claim result is not confirmed yet. Check again shortly.'),
      findsNothing,
    );
    expect(find.text('Received'), findsWidgets);
    expect(find.text('Check status'), findsNothing);
  });

  testWidgets('leaving an outcome resets the next redeem flow', (tester) async {
    final operations = FakePaymentLinkOperations(
      receivedRecords: [
        PaymentLinkReceivedRecord.fromLink(incomingLink).copyWith(
          availability: PaymentLinkAvailability.noBalance,
          archived: true,
        ),
      ],
    );
    await pumpPaymentLinksScreen(tester, operations: operations);
    await tester.tap(find.text('Received'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Archived (1)'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('View card'));
    await tester.pumpAndSettle();
    expect(find.text('Restore card'), findsOneWidget);
    await tester.tap(find.text('My Cards'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Redeem a card'));
    await tester.pumpAndSettle();
    expect(find.text('Restore card'), findsNothing);
    expect(find.text('Check status'), findsNothing);
    expect(find.text('Paste card link'), findsOneWidget);
  });

  for (final settings in [
    (true, true, true),
    (true, true, false),
    (false, true, true),
    (true, false, true),
  ]) {
    testWidgets('Redeem card shows only the saved fiat snapshot $settings', (
      tester,
    ) async {
      await pumpPaymentLinksScreen(
        tester,
        bootstrap: homeBootstrap,
        pricingEnabled: settings.$1,
      );

      final link = VizorPaymentLink(
        network: incomingLink.network,
        address: incomingLink.address,
        amountZatoshi: incomingLink.amountZatoshi,
        mnemonic: incomingLink.mnemonic,
        birthdayHeight: incomingLink.birthdayHeight,
        label: incomingLink.label,
        createdAt: incomingLink.createdAt,
        presentation: PaymentLinkPresentation(
          artworkId: 'ruby',
          message: settings.$3 ? 'Congratulations!' : null,
          fiatSnapshot: settings.$2
              ? const PaymentLinkFiatSnapshot(amount: 142.23)
              : null,
        ),
      );
      final container = ProviderScope.containerOf(
        tester.element(find.byType(MaterialApp)),
      );
      container
          .read(paymentLinkIntakeProvider.notifier)
          .receive(link.toUri().toString());
      await tester.pumpAndSettle();
      expect(find.byType(PaymentLinkGiftCard), findsWidgets);
      expect(
        find.text(r'$142.23'),
        settings.$1 && settings.$2 ? findsOneWidget : findsNothing,
      );
      // The current test market price would value this card at $445.
      expect(find.text(r'$445.00'), findsNothing);
      expect(find.text('Fiat unavailable'), findsNothing);
    });
  }

  setUpAll(loadPaymentLinksTestFonts);

  testWidgets(
    'amount screen shows fiat loading and the latest converted value',
    (tester) async {
      final source = _PendingCardPrice();
      await pumpPaymentLinksScreen(tester, marketDataSource: source);
      await tester.tap(find.text('Create new card'));
      await tester.pump(const Duration(milliseconds: 400));
      final editor = find.byKey(const ValueKey('payment_link_amount_editor'));
      final loading = find.byKey(
        const ValueKey('payment_link_fiat_loading_placeholder'),
      );
      expect(loading, findsNothing);

      await tester.enterText(editor, '4.45');
      await tester.pump();
      expect(loading, findsOneWidget);
      await tester.enterText(editor, '2');
      await tester.pump();
      source.result.complete(const ZecMarketData(usdPrice: 100));
      await tester.pumpAndSettle();
      final fiat = find.text(r'≈ $200.00');
      expect(fiat, findsOneWidget);
      expect(find.text(r'≈ $445.00'), findsNothing);
      expect(loading, findsNothing);
      expect(
        tester.getBottomLeft(fiat).dy,
        lessThan(tester.getTopLeft(editor).dy),
      );

      await tester.enterText(editor, '3');
      await tester.pumpAndSettle();
      expect(find.text(r'≈ $300.00'), findsOneWidget);
      expect(fiat, findsNothing);

      await tester.enterText(editor, '');
      await tester.pumpAndSettle();
      expect(find.text(r'≈ $300.00'), findsNothing);
      expect(find.text('Fiat unavailable'), findsNothing);
      expect(loading, findsNothing);

      await tester.enterText(editor, '0');
      await tester.pumpAndSettle();
      expect(find.text(r'≈ $0.00'), findsOneWidget);
      for (final amount in ['2', '', '2', '0', '2']) {
        await tester.enterText(editor, amount);
        await tester.pump();
        expect(loading, findsNothing);
        if (amount == '2') expect(find.text(r'≈ $200.00'), findsOneWidget);
        expect(source.fetchCount, 1);
      }
    },
  );

  testWidgets('review retains fiat and only shimmers on a price refresh', (
    tester,
  ) async {
    final source = _RefreshingCardPrice();
    await pumpPaymentLinksScreen(tester, marketDataSource: source);
    await tester.tap(find.text('Create new card'));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.enterText(
      find.byKey(const ValueKey('payment_link_amount_editor')),
      '2',
    );
    await tester.pump();
    source.requests.single.complete(const ZecMarketData(usdPrice: 100));
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(const ValueKey('payment_link_amount_continue_button')),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Skip message'));
    await tester.pump();
    final loading = find.byKey(
      const ValueKey('payment_link_fiat_loading_placeholder'),
    );
    expect(find.text(r'$200.00'), findsOneWidget);
    expect(loading, findsNothing);
    expect(source.requests, hasLength(1));
    await tester.pumpAndSettle();
    final scroll = tester.widget<SingleChildScrollView>(
      find.byKey(const ValueKey('app_pane_scroll_view')),
    );
    expect(scroll.controller!.position.maxScrollExtent, 0);

    await tester.pump(zecMarketDataRefreshInterval);
    await tester.pump();
    expect(source.requests, hasLength(2));
    expect(loading, findsOneWidget);
    source.requests.last.complete(const ZecMarketData(usdPrice: 120));
    await tester.pumpAndSettle();
    expect(find.text(r'$240.00'), findsOneWidget);
    expect(loading, findsNothing);

    await tester.tap(find.text('Create'));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey('payment_link_amount_editor')),
      '3',
    );
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(const ValueKey('payment_link_amount_continue_button')),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Skip message'));
    await tester.pump();
    expect(find.text(r'$360.00'), findsOneWidget);
    expect(loading, findsNothing);
    expect(source.requests, hasLength(2));
    expect(tester.takeException(), isNull);
  });

  testWidgets('fiat fetch failure keeps the amount screen usable', (
    tester,
  ) async {
    final source = _PendingCardPrice();
    await pumpPaymentLinksScreen(tester, marketDataSource: source);
    await tester.tap(find.text('Create new card'));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.enterText(
      find.byKey(const ValueKey('payment_link_amount_editor')),
      '2',
    );
    await tester.pump();
    source.result.complete(null);
    await tester.pumpAndSettle();
    expect(find.text('Fiat unavailable'), findsNothing);
    expect(
      find.byKey(const ValueKey('payment_link_fiat_loading_placeholder')),
      findsNothing,
    );
    expect(
      tester
          .widget<AppButton>(
            find.byKey(const ValueKey('payment_link_amount_continue_button')),
          )
          .onPressed,
      isNotNull,
    );
  });

  testWidgets('only a price refresh restarts the amount skeleton', (
    tester,
  ) async {
    final source = _RefreshingCardPrice();
    await pumpPaymentLinksScreen(tester, marketDataSource: source);
    await tester.tap(find.text('Create new card'));
    await tester.pump(const Duration(milliseconds: 400));
    final editor = find.byKey(const ValueKey('payment_link_amount_editor'));
    final loading = find.byKey(
      const ValueKey('payment_link_fiat_loading_placeholder'),
    );
    await tester.enterText(editor, '2');
    await tester.pump();
    source.requests.single.complete(const ZecMarketData(usdPrice: 100));
    await tester.pumpAndSettle();
    expect(find.text(r'≈ $200.00'), findsOneWidget);
    expect(loading, findsNothing);

    await tester.pump(zecMarketDataRefreshInterval);
    await tester.pump();
    expect(source.requests, hasLength(2));
    expect(loading, findsOneWidget);
    expect(find.text(r'≈ $200.00'), findsNothing);
    await tester.enterText(editor, '3');
    await tester.pump();
    expect(source.requests, hasLength(2));
    source.requests.last.complete(const ZecMarketData(usdPrice: 120));
    await tester.pumpAndSettle();
    expect(find.text(r'≈ $360.00'), findsOneWidget);
    expect(loading, findsNothing);

    await tester.pump(zecMarketDataRefreshInterval);
    await tester.pump();
    expect(source.requests, hasLength(3));
    expect(loading, findsOneWidget);
    source.requests.last.complete(null);
    await tester.pumpAndSettle();
    expect(find.text(r'≈ $360.00'), findsOneWidget);
    expect(loading, findsNothing);
  });

  testWidgets('disabled pricing hides fiat and skips the price request', (
    tester,
  ) async {
    final source = _PendingCardPrice();
    await pumpPaymentLinksScreen(
      tester,
      marketDataSource: source,
      pricingEnabled: false,
    );
    await tester.tap(find.text('Create new card'));
    await tester.pumpAndSettle();
    for (final amount in ['0', '2']) {
      await tester.enterText(
        find.byKey(const ValueKey('payment_link_amount_editor')),
        amount,
      );
      await tester.pumpAndSettle();
      expect(find.textContaining(r'$'), findsNothing);
      expect(find.text('Fiat unavailable'), findsNothing);
      expect(
        find.byKey(const ValueKey('payment_link_fiat_loading_placeholder')),
        findsNothing,
      );
    }
    expect(source.fetchCount, 0);
  });

  testWidgets('shows the truthful landing and help copy', (tester) async {
    await pumpPaymentLinksScreen(tester);

    expect(
      find.byKey(const ValueKey('payment_links_desktop_screen')),
      findsOneWidget,
    );
    expect(find.text('No Gift Cards yet'), findsOneWidget);

    await tester.tap(find.text('How gift cards work'));
    await tester.pumpAndSettle();

    expect(
      find.text(
        'Enter amount to gift, pick a design, add a message (optional) '
        'and create your Card with a single click.',
      ),
      findsOneWidget,
    );
    expect(find.textContaining('claim secret'), findsOneWidget);
    expect(
      find.textContaining('All data in the link is encrypted'),
      findsNothing,
    );
    expect(
      find.text(
        'Recipient can redeem the Card in their Vizor wallet using the Link. '
        'The sender covers the deposit and redeem fees, so the recipient '
        'receives the full Card amount.',
      ),
      findsOneWidget,
    );

    final modalRect = tester.getRect(find.byType(AppModalCard));
    expect(modalRect.size, const Size(312, 420));
    final closeRect = tester.getRect(
      find.byKey(const ValueKey('payment_link_help_close_button')),
    );
    expect(closeRect.center.dx, modalRect.center.dx);
    expect(modalRect.bottom - closeRect.bottom, AppSpacing.md);

    await tester.tap(
      find.byKey(const ValueKey('payment_link_help_close_button')),
    );
    await tester.pumpAndSettle();

    expect(find.text('No Gift Cards yet'), findsOneWidget);
  });

  testWidgets('landing text actions expose visible desktop hover feedback', (
    tester,
  ) async {
    await pumpPaymentLinksScreen(tester);

    final hoverFeedback = find.byKey(
      const ValueKey('payment_link_text_action_hover_How gift cards work'),
    );
    expect(tester.widget<AnimatedOpacity>(hoverFeedback).opacity, 1);

    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    addTearDown(mouse.removePointer);
    await mouse.addPointer();
    await mouse.moveTo(tester.getCenter(find.text('How gift cards work')));
    await tester.pump(const Duration(milliseconds: 120));

    expect(tester.widget<AnimatedOpacity>(hoverFeedback).opacity, lessThan(1));
  });

  testWidgets('enables creation after the local review is complete', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    final operations = FakePaymentLinkOperations();
    final clipboard = FakePaymentLinkClipboard();
    await pumpPaymentLinksScreen(
      tester,
      operations: operations,
      clipboard: clipboard,
    );

    await tester.tap(find.text('Create new card'));
    await tester.pumpAndSettle();

    final amountEditor = find.byKey(
      const ValueKey('payment_link_amount_editor'),
    );
    expect(find.text('Use max: 142.2298'), findsOneWidget);
    expect(find.byKey(const ValueKey('payment_link_max_button')), findsNothing);
    final amountField = tester.widget<EditableText>(amountEditor);
    expect(amountField.focusNode.hasFocus, isFalse);
    expect(amountField.cursorColor.a, greaterThan(0));
    expect(amountField.cursorOpacityAnimates, isTrue);
    expect(
      tester
          .widget<MouseRegion>(
            find.byKey(
              const ValueKey('payment_link_amount_input_mouse_region'),
            ),
          )
          .cursor,
      SystemMouseCursors.text,
    );
    expect(
      find.ancestor(
        of: amountEditor,
        matching: find.byWidgetPredicate(
          (widget) =>
              widget is MouseRegion && widget.cursor == SystemMouseCursors.text,
        ),
      ),
      findsWidgets,
    );
    final amountSemantics = find.semantics.byLabel(
      RegExp(r'^Gift card amount input(?:\n|$)'),
    );
    expect(amountSemantics, findsOne);
    expect(find.semantics.byFlag(SemanticsFlag.isTextField), findsOne);
    final amountNode = amountSemantics.evaluate().single;
    expect(amountNode.flagsCollection.isTextField, isTrue);
    expect(amountNode.label, startsWith('Gift card amount input'));

    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    addTearDown(mouse.removePointer);
    await mouse.addPointer();
    await mouse.moveTo(tester.getCenter(amountEditor));
    await tester.pump(const Duration(milliseconds: 120));
    expect(
      find.byKey(const ValueKey('payment_link_amount_hover_ring')),
      findsOneWidget,
    );

    await tester.tap(amountEditor);
    await tester.pump();
    expect(
      tester.widget<EditableText>(amountEditor).focusNode.hasFocus,
      isTrue,
    );
    expect(
      amountSemantics.evaluate().single.getSemanticsData().hasAction(
        SemanticsAction.setText,
      ),
      isTrue,
    );
    expect(
      find.byKey(const ValueKey('payment_link_amount_focus_ring')),
      findsNothing,
    );

    await tester.enterText(amountEditor, '1.25');
    await tester.pump(const Duration(milliseconds: 350));
    await tester.pumpAndSettle();

    expect(amountSemantics.evaluate().single.value, '1.25');

    final editableRoot = tester.renderObject(amountEditor);
    final caretRect = globalCaretRect(
      findRenderEditable(editableRoot),
      '1.25'.length,
    );
    final editorRect = tester.getRect(amountEditor);
    expect(caretRect.width, greaterThan(0));
    expect(caretRect.height, greaterThan(0));
    expect(editorRect.overlaps(caretRect), isTrue);

    expect(
      find.descendant(
        of: find.byType(PaymentLinkGiftCard),
        matching: find.text('1.25'),
      ),
      findsOneWidget,
    );

    expect(find.text('Use max: 142.2298'), findsNothing);
    expect(find.text('Max'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('payment_link_max_button')));
    await tester.pump();
    expect(
      tester.widget<EditableText>(amountEditor).controller.text,
      '142.2298',
    );
    await tester.enterText(amountEditor, '1.25');
    await tester.pump(const Duration(milliseconds: 350));
    await tester.pumpAndSettle();

    await tester.tap(
      find.byKey(const ValueKey('payment_link_amount_continue_button')),
    );
    await tester.pumpAndSettle();
    expect(find.text('Add Message'), findsOneWidget);

    final messageEditor = find.byKey(
      const ValueKey('payment_link_message_editor'),
    );
    expect(messageEditor, findsNothing);
    expect(find.text('Start typing…'), findsOneWidget);
    expect(
      tester
          .widget<PaymentLinkCardFlip>(find.byType(PaymentLinkCardFlip))
          .showBack,
      isFalse,
    );

    await tester.tap(find.text('Start typing…'));
    await tester.pump();
    expect(
      tester
          .widget<PaymentLinkCardFlip>(find.byType(PaymentLinkCardFlip))
          .showBack,
      isTrue,
    );
    await tester.pump(const Duration(milliseconds: 250));
    await tester.pump();
    expect(messageEditor, findsOneWidget);
    expect(tester.widget<TextField>(messageEditor).focusNode?.hasFocus, isTrue);
    expect(
      tester.widget<TextField>(messageEditor).decoration?.hintText,
      isNull,
    );

    await tester.enterText(messageEditor, 'For you');
    await tester.pump();

    expect(tester.widget<TextField>(messageEditor).focusNode?.hasFocus, isTrue);
    expect(find.text('For you'), findsOneWidget);
    expect(
      tester.widget<TextField>(messageEditor).decoration?.hintText,
      isNull,
    );
    expect(find.text('121/128'), findsOneWidget);

    var continueButton = tester.widget<AppButton>(
      find.widgetWithText(AppButton, 'Review & confirm'),
    );
    expect(continueButton.onPressed, isNotNull);

    await tester.enterText(
      messageEditor,
      List.filled(25, '👨‍👩‍👧‍👦').join(),
    );
    await tester.pump();
    expect(
      find.text('This message is too large. Try using fewer complex emoji.'),
      findsOneWidget,
    );
    continueButton = tester.widget<AppButton>(
      find.widgetWithText(AppButton, 'Review & confirm'),
    );
    expect(continueButton.onPressed, isNull);

    await tester.enterText(messageEditor, List.filled(128, '한').join());
    await tester.pump();
    expect(
      find.text('This message is too large. Try using fewer complex emoji.'),
      findsNothing,
    );
    expect(find.text('0/128'), findsOneWidget);
    continueButton = tester.widget<AppButton>(
      find.widgetWithText(AppButton, 'Review & confirm'),
    );
    expect(continueButton.onPressed, isNotNull);

    await tester.enterText(messageEditor, 'For you');
    await tester.pump();

    await tester.tap(find.bySemanticsLabel('Delete gift card message'));
    await tester.pump();
    expect(tester.widget<TextField>(messageEditor).controller?.text, isEmpty);
    expect(find.text('128/128'), findsOneWidget);
    continueButton = tester.widget<AppButton>(
      find.widgetWithText(AppButton, 'Continue'),
    );
    expect(continueButton.onPressed, isNull);

    await tester.enterText(messageEditor, '   \n');
    await tester.pump();
    continueButton = tester.widget<AppButton>(
      find.widgetWithText(AppButton, 'Continue'),
    );
    expect(continueButton.onPressed, isNull);

    await tester.enterText(messageEditor, 'For you');
    await tester.pump();
    await tester.tap(find.text('Review & confirm'));
    await tester.pumpAndSettle();
    expect(find.text('Card amount'), findsOneWidget);
    expect(find.text('Card fee (deposit + redeem)'), findsOneWidget);
    expect(find.text('1.2502 ZEC'), findsOneWidget);
    expect(find.text(r'$125.00'), findsOneWidget);
    expect(
      tester
          .widget<PaymentLinkCardFlip>(find.byType(PaymentLinkCardFlip))
          .showBack,
      isFalse,
    );
    expect(find.text('For you'), findsNothing);

    await tester.tap(find.bySemanticsLabel('Reveal gift card message'));
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<PaymentLinkCardFlip>(find.byType(PaymentLinkCardFlip))
          .showBack,
      isTrue,
    );
    expect(find.text('For you'), findsOneWidget);

    await tester.tap(find.bySemanticsLabel('Show gift card front'));
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<PaymentLinkCardFlip>(find.byType(PaymentLinkCardFlip))
          .showBack,
      isFalse,
    );

    expect(find.text(r'$125.00'), findsOneWidget);

    await tester.tap(find.text('Add Message'));
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(messageEditor).controller?.text, 'For you');

    await tester.tap(find.text('Skip message'));
    await tester.pumpAndSettle();
    expect(find.text('Card amount'), findsOneWidget);
    expect(find.byType(PaymentLinkCardFlip), findsNothing);

    final confirmButton = tester.widget<AppButton>(
      find
          .ancestor(
            of: find.text('Create card'),
            matching: find.byType(AppButton),
          )
          .first,
    );
    expect(confirmButton.onPressed, isNotNull);
    await tester.tap(find.text('Create card'));
    await tester.pumpAndSettle();

    expect(operations.createdAmounts, [BigInt.from(125000000)]);
    expect(operations.createdFiatSnapshots.single!.amount, 125);
    expect(operations.createdFromAccounts, ['account-1']);
    expect(find.text('Ready to share'), findsOneWidget);

    await tester.tap(find.text('Copy link'));
    await tester.pumpAndSettle();
    expect(operations.sharedLinks, hasLength(1));
    expect(clipboard.copiedSecrets, hasLength(1));
    semantics.dispose();
  });

  testWidgets('holds Gift Card funding for the network upgrade', (
    tester,
  ) async {
    final operations = FakePaymentLinkOperations();
    await pumpPaymentLinksScreen(
      tester,
      operations: operations,
      upgradeWindow: const NetworkUpgradeWindowState(
        nextActivationHeight: 3543405,
        holdsTransactions: true,
      ),
    );

    await tester.tap(find.text('Create new card'));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey('payment_link_amount_editor')),
      '0.1',
    );
    await tester.pump(const Duration(milliseconds: 350));
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(const ValueKey('payment_link_amount_continue_button')),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Skip message'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Create card'));
    await tester.pumpAndSettle();

    expect(operations.createdAmounts, isEmpty);
    expect(find.text(networkUpgradeHoldText(testL10n)), findsOneWidget);
  });

  testWidgets(
    'retries recovery metadata without submitting Gift Card funding twice',
    (tester) async {
      final operations = FakePaymentLinkOperations(
        fundingMetadataSavedOnCreate: false,
      );
      await pumpPaymentLinksScreen(tester, operations: operations);

      await tester.tap(find.text('Create new card'));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('payment_link_amount_editor')),
        '0.1',
      );
      await tester.pump(const Duration(milliseconds: 350));
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('payment_link_amount_continue_button')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Skip message'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Create card'));
      await tester.pumpAndSettle();

      expect(operations.createdAmounts, [BigInt.from(10000000)]);
      expect(find.text('Try saving again'), findsOneWidget);
      expect(
        find.textContaining(
          'Funding was sent, but the gift card could not be saved.',
        ),
        findsOneWidget,
      );
      expect(find.text('Ready to share'), findsNothing);

      await tester.tap(find.text('Try saving again'));
      await tester.pumpAndSettle();

      expect(operations.createdAmounts, [BigInt.from(10000000)]);
      expect(operations.fundingMetadataRetries, 1);
      expect(find.text('Ready to share'), findsOneWidget);
      expect(operations.records.single.state, PaymentLinkRecoveryState.funded);
      expect(operations.records.single.fundingTxids, 'funding-txid');
    },
  );

  for (final typed in [false, true]) {
    testWidgets('gift rechecks Max when funds mature (typed=$typed)', (
      tester,
    ) async {
      SyncState at(bool mature) => SyncState(
        accountUuid: 'account-1',
        hasAccountScopedData: true,
        isSyncComplete: true,
        scannedHeight: 100,
        chainTipHeight: 100,
        spendableBalance: BigInt.from(mature ? 200000000 : 100000000),
        pendingSpendable: PendingSpendable(
          tipHeight: 100,
          entries: [
            if (!mature)
              rust_sync.PendingSpendableEntry(
                pool: 'ironwood',
                txidHex: 'receipt',
                value: BigInt.from(100000000),
                confirmations: 1,
                blocksUntilSpendable: 5,
                isChange: false,
              ),
          ],
        ),
      );
      final sync = FakeSyncNotifier(at(false));
      final operations = FakePaymentLinkOperations();
      await pumpPaymentLinksScreen(
        tester,
        syncNotifier: sync,
        operations: operations,
        feeSchedule: const BlockSpacing(
          preNu7BlockSeconds: 75,
          nu7BlockSeconds: 25,
          nu7ActivationHeight: 1,
        ),
      );
      await tester.tap(find.text('Create new card'));
      await tester.pumpAndSettle();
      final previous = operations.maxQuotedAccounts.length;
      if (typed) {
        await tester.enterText(
          find.byKey(const ValueKey('payment_link_amount_editor')),
          '1.5',
        );
        await tester.pumpAndSettle();
        expect(find.text('Available in 1–3 min'), findsOneWidget);
        expect(find.text('Above your maximum ZEC'), findsNothing);
      }
      sync.emit(at(true));
      await tester.pumpAndSettle();
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pumpAndSettle();
      expect(operations.maxQuotedAccounts.length, previous + 1);
      expect(find.text('Available in 1–3 min'), findsNothing);
      final button = tester.widget<AppButton>(
        find.byKey(const ValueKey('payment_link_amount_continue_button')),
      );
      expect(button.onPressed, typed ? isNotNull : isNull);
      expect(operations.createdAmounts, isEmpty);
    });
  }

  testWidgets(
    'disables Continue when the Card amount and fees exceed balance',
    (tester) async {
      await pumpPaymentLinksScreen(
        tester,
        spendableBalance: BigInt.from(100000000),
      );

      await tester.tap(find.text('Create new card'));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('payment_link_amount_editor')),
        '1',
      );
      await tester.pump();

      expect(find.text('Above your maximum ZEC'), findsOneWidget);
      final selectorRect = tester.getRect(
        find.byType(PaymentLinkCardSelectorRail),
      );
      final errorRect = tester.getRect(
        find.byKey(const ValueKey('payment_link_amount_supporting_text')),
      );
      expect(errorRect.top - selectorRect.bottom, AppSpacing.s);
      expect(find.text('Enter amount'), findsOneWidget);
      expect(
        tester
            .widget<AppButton>(
              find.byKey(const ValueKey('payment_link_amount_continue_button')),
            )
            .onPressed,
        isNull,
      );
    },
  );

  testWidgets('estimates the Card fee automatically after sync completes', (
    tester,
  ) async {
    final operations = FakePaymentLinkOperations();
    final syncNotifier = FakeSyncNotifier(
      SyncState(
        accountUuid: 'account-1',
        hasAccountScopedData: true,
        isSyncing: true,
        isSyncComplete: false,
        percentage: 0.7,
        displayTargetPercentage: 0.7,
        spendableBalance: BigInt.from(14223000000),
        displaySpendableBalance: BigInt.from(14223000000),
      ),
    );
    await pumpPaymentLinksScreen(
      tester,
      operations: operations,
      syncNotifier: syncNotifier,
    );

    await tester.tap(find.text('Create new card'));
    await tester.pump();
    await tester.enterText(
      find.byKey(const ValueKey('payment_link_amount_editor')),
      '0.1',
    );
    await tester.pump();

    expect(
      find.text('Card fee will be estimated when wallet sync completes.'),
      findsOneWidget,
    );
    expect(operations.quotedAccounts, isEmpty);
    expect(
      tester
          .widget<AppButton>(
            find.byKey(const ValueKey('payment_link_amount_continue_button')),
          )
          .onPressed,
      isNull,
    );

    syncNotifier.emit(
      SyncState(
        accountUuid: 'account-1',
        hasAccountScopedData: true,
        isSyncComplete: true,
        percentage: 1,
        displayTargetPercentage: 1,
        spendableBalance: BigInt.from(14223000000),
        displaySpendableBalance: BigInt.from(14223000000),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    await tester.pump();

    expect(operations.quotedAccounts, ['account-1']);
    expect(
      find.text('Card fee will be estimated when wallet sync completes.'),
      findsNothing,
    );
    expect(
      tester
          .widget<AppButton>(
            find.byKey(const ValueKey('payment_link_amount_continue_button')),
          )
          .onPressed,
      isNotNull,
    );
  });

  testWidgets('uses one confirmation after an uncertain funding restart', (
    tester,
  ) async {
    final operations = FakePaymentLinkOperations(
      records: [fundedRecovery],
      fundingConfirmationCount: 0,
    );
    await pumpPaymentLinksScreen(tester, operations: operations);

    expect(find.text('Unverified'), findsOneWidget);
    expect(find.bySemanticsLabel('Copy gift card link'), findsNothing);

    operations.fundingConfirmationCount = 1;
    await tester.pump(const Duration(seconds: 10));
    await tester.pumpAndSettle();

    // Funding readiness does not establish whether the card has been used.
    expect(find.text('Unverified'), findsOneWidget);
    expect(find.bySemanticsLabel('Copy gift card link'), findsOneWidget);
  });

  testWidgets('removes an unshared Card after funding expires', (tester) async {
    final operations = FakePaymentLinkOperations(
      records: [fundedRecovery],
      fundingConfirmationCount: 0,
    );
    await pumpPaymentLinksScreen(tester, operations: operations);

    expect(find.text('Unverified'), findsOneWidget);

    operations.expireFundingOnInspect = true;
    await tester.pump(const Duration(seconds: 10));
    await tester.pumpAndSettle();

    expect(operations.records, isEmpty);
    expect(find.text('Unverified'), findsNothing);
  });

  testWidgets('makes the link available after funding is accepted', (
    tester,
  ) async {
    final operations = FakePaymentLinkOperations(fundingConfirmationCount: 0);
    await pumpPaymentLinksScreen(tester, operations: operations);

    await tester.tap(find.text('Create new card'));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey('payment_link_amount_editor')),
      '0.1',
    );
    await tester.pump(const Duration(milliseconds: 350));
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(const ValueKey('payment_link_amount_continue_button')),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Skip message'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Create card'));
    await tester.pumpAndSettle();

    expect(find.text('Copy link'), findsOneWidget);
    expect(find.text('Ready to share'), findsOneWidget);
    expect(find.byType(PaymentLinkConfetti), findsOneWidget);
  });

  testWidgets(
    'waits for one confirmation when broadcast acceptance is unsure',
    (tester) async {
      final operations = FakePaymentLinkOperations(
        fundingBroadcastAcceptedOnCreate: false,
        fundingConfirmationCount: 0,
      );
      await pumpPaymentLinksScreen(tester, operations: operations);

      await tester.tap(find.text('Create new card'));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('payment_link_amount_editor')),
        '0.1',
      );
      await tester.pump(const Duration(milliseconds: 350));
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('payment_link_amount_continue_button')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Skip message'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Create card'));
      await tester.pumpAndSettle();

      expect(find.text('Wait 1:15 to get the link'), findsOneWidget);
      expect(find.text('Copy link'), findsNothing);

      operations.fundingConfirmationCount = 1;
      await tester.pump(const Duration(seconds: 10));
      await tester.pumpAndSettle();

      expect(find.text('Copy link'), findsOneWidget);
    },
  );

  testWidgets('shows a separate state when a valid link has no balance', (
    tester,
  ) async {
    final operations = FakePaymentLinkOperations(claimable: false);
    final clipboard = FakePaymentLinkClipboard(
      text: incomingLink.toUri().toString(),
    );
    await pumpPaymentLinksScreen(
      tester,
      operations: operations,
      clipboard: clipboard,
    );

    await tester.tap(find.text('Redeem a card'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Paste card link'));
    await tester.pumpAndSettle();

    expect(
      find.text(
        'This gift card is empty, or its balance doesn’t cover the network fee.',
      ),
      findsOneWidget,
    );
    expect(find.text('The link doesn’t look legit.'), findsNothing);
  });

  testWidgets('waits for confirmations before exposing the claim action', (
    tester,
  ) async {
    final operations = FakePaymentLinkOperations(
      claimable: false,
      waitingForFundingConfirmations: true,
      fundingConfirmationCount: 1,
    );
    final clipboard = FakePaymentLinkClipboard(
      text: incomingLink.toUri().toString(),
    );
    await pumpPaymentLinksScreen(
      tester,
      operations: operations,
      clipboard: clipboard,
    );

    await tester.tap(find.text('Redeem a card'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Paste card link'));
    await tester.pumpAndSettle();

    expect(
      find.text('Your gift will be ready to claim shortly.'),
      findsOneWidget,
    );
    expect(find.text('Wait 1:15 to claim'), findsOneWidget);
    expect(find.text('Claim the gift card'), findsNothing);

    operations
      ..claimable = true
      ..waitingForFundingConfirmations = false
      ..fundingConfirmationCount = kPaymentLinkClaimConfirmationTarget;
    await tester.pump(const Duration(seconds: 10));
    await tester.pumpAndSettle();

    expect(find.text('Claim the gift card'), findsOneWidget);
    expect(
      find.text('Your gift will be ready to claim shortly.'),
      findsNothing,
    );
  });

  testWidgets('the claim button says what the fee leaves', (tester) async {
    await pumpPaymentLinksScreen(
      tester,
      operations: FakePaymentLinkOperations()
        ..claimableZatoshi = incomingLink.amountZatoshi - BigInt.from(110000),
      clipboard: FakePaymentLinkClipboard(
        text: incomingLink.toUri().toString(),
      ),
    );

    await tester.tap(find.text('Redeem a card'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Paste card link'));
    await tester.pumpAndSettle();

    expect(find.text('Claim 4.4489 ZEC after the fee'), findsOneWidget);
  });

  testWidgets(
    'leaving a new confirmation-wait preview does not save the Card',
    (tester) async {
      final operations = FakePaymentLinkOperations(
        claimable: false,
        waitingForFundingConfirmations: true,
        fundingConfirmationCount: 2,
      );
      final clipboard = FakePaymentLinkClipboard(
        text: incomingLink.toUri().toString(),
      );
      await pumpPaymentLinksScreen(
        tester,
        operations: operations,
        clipboard: clipboard,
      );

      await tester.tap(find.text('Redeem a card'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Paste card link'));
      await tester.pumpAndSettle();

      expect(
        find.text('Your gift will be ready to claim shortly.'),
        findsOneWidget,
      );

      await tester.tap(find.widgetWithText(AppBackLink, 'Home'));
      await tester.pumpAndSettle();

      expect(operations.retainedClaimAddresses, isEmpty);
      expect(operations.discardedClaimAddresses, [incomingLink.address]);
      expect(operations.receivedRecords, isEmpty);
      expect(
        find.text('Your gift will be ready to claim shortly.'),
        findsNothing,
      );
      expect(find.text('No Gift Cards yet'), findsOneWidget);
      expect(find.text('Claim'), findsNothing);
    },
  );

  testWidgets('leaving a preview stops a later account switch from reopening '
      'redeem', (tester) async {
    final accountNotifier = SwitchablePaymentLinkAccountNotifier();
    final operations = FakePaymentLinkOperations();
    final clipboard = FakePaymentLinkClipboard(
      text: incomingLink.toUri().toString(),
    );
    await pumpPaymentLinksScreen(
      tester,
      operations: operations,
      clipboard: clipboard,
      accountNotifier: accountNotifier,
      bootstrap: twoAccountBootstrap,
    );

    await tester.tap(find.text('Redeem a card'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Paste card link'));
    await tester.pumpAndSettle();

    expect(find.text('You\u2019ve received\na gift card!'), findsOneWidget);

    await tester.tap(find.text('Cards'));
    await tester.pumpAndSettle();

    expect(operations.discardedClaimAddresses, [incomingLink.address]);

    accountNotifier.setActiveAccount('account-2');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(find.text('Paste card link'), findsNothing);
    expect(find.textContaining('Active account changed.'), findsNothing);
    expect(find.text('No Gift Cards yet'), findsOneWidget);
  });

  testWidgets(
    'hardware creation opens Keystone signing and releases on cancel',
    (tester) async {
      final hardwareSigning = FakePaymentLinkHardwareSigningService();
      await pumpPaymentLinksScreen(
        tester,
        bootstrap: hardwareBootstrap,
        hardwareSigning: hardwareSigning,
      );

      await tester.tap(find.text('Create new card'));
      await tester.pumpAndSettle();
      await _selectRuby(tester);
      await tester.enterText(
        find.byKey(const ValueKey('payment_link_amount_editor')),
        '0.1',
      );
      await tester.pump(const Duration(milliseconds: 350));
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('payment_link_amount_continue_button')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Start typing…'));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('payment_link_message_editor')),
        'For Keystone',
      );
      await tester.pump();
      await tester.tap(find.text('Review & confirm'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Create card'));

      for (var i = 0; i < 20 && hardwareSigning.createdAmounts.isEmpty; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }

      expect(hardwareSigning.createdAmounts, [BigInt.from(10000000)]);
      expect(hardwareSigning.createdFromAccounts, ['hardware-account']);
      expect(hardwareSigning.createdArtworkIds, ['ruby']);
      expect(hardwareSigning.createdMessages, ['For Keystone']);
      expect(find.byType(AirgappedSigningModal), findsOneWidget);
      expect(find.text('Sign gift card on Keystone'), findsOneWidget);

      await tester.tap(find.text('Cancel'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      expect(hardwareSigning.discardedDrafts, [BigInt.one]);
      expect(find.byType(AirgappedSigningModal), findsNothing);
      expect(
        find.text('Card amount'),
        findsOneWidget,
        reason: tester
            .widgetList<Text>(find.byType(Text))
            .map((widget) => widget.data)
            .whereType<String>()
            .join(' | '),
      );
    },
  );

  testWidgets(
    'new cards select a valid design and keep preview and selection in sync',
    (tester) async {
      await pumpPaymentLinksScreen(tester);

      void expectArtwork(PaymentLinkCardArtwork artwork) {
        expect(
          tester
              .widget<PaymentLinkGiftCard>(find.byType(PaymentLinkGiftCard))
              .artwork,
          artwork,
        );
        final selected = tester
            .widgetList<PaymentLinkCardSelector>(
              find.byType(PaymentLinkCardSelector),
            )
            .where((selector) => selector.selected);
        expect(selected.map((selector) => selector.artwork), [artwork]);
      }

      await tester.tap(find.text('Create new card'));
      await tester.pumpAndSettle();
      expectArtwork(expectNewCardSelection(tester));

      final otherDesign = find
          .byType(PaymentLinkCardSelector)
          .hitTestable()
          .evaluate()
          .map((element) => element.widget as PaymentLinkCardSelector)
          .firstWhere((selector) => !selector.selected);
      await tester.tap(find.byKey(otherDesign.key!));
      await tester.pumpAndSettle();
      expectArtwork(otherDesign.artwork);
      await tester.pump();
      expectArtwork(otherDesign.artwork);

      await tester.tap(find.widgetWithText(AppBackLink, 'Home'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Create new card'));
      await tester.pumpAndSettle();
      expectArtwork(expectNewCardSelection(tester));
    },
  );

  testWidgets('sends the selected artwork and message through creation', (
    tester,
  ) async {
    final operations = FakePaymentLinkOperations();
    await pumpPaymentLinksScreen(tester, operations: operations);

    await tester.tap(find.text('Create new card'));
    await tester.pumpAndSettle();
    await _selectRuby(tester);
    await tester.enterText(
      find.byKey(const ValueKey('payment_link_amount_editor')),
      '0.1',
    );
    await tester.pump(const Duration(milliseconds: 350));
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(const ValueKey('payment_link_amount_continue_button')),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Start typing…'));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey('payment_link_message_editor')),
      'Congratulations!',
    );
    await tester.pump();
    await tester.tap(find.text('Review & confirm'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Create card'));
    await tester.pumpAndSettle();

    expect(operations.createdArtworkIds, ['ruby']);
    expect(operations.createdMessages, ['Congratulations!']);
  });

  testWidgets(
    'requotes and returns to amount when the active account changes',
    (tester) async {
      final operations = FakePaymentLinkOperations();
      final accountNotifier = SwitchablePaymentLinkAccountNotifier();
      final syncNotifier = FakeSyncNotifier(
        SyncState(
          accountUuid: 'account-1',
          hasAccountScopedData: true,
          isSyncComplete: true,
          percentage: 1,
          displayTargetPercentage: 1,
          spendableBalance: BigInt.from(14223000000),
          displaySpendableBalance: BigInt.from(14223000000),
        ),
      );
      await pumpPaymentLinksScreen(
        tester,
        operations: operations,
        accountNotifier: accountNotifier,
        bootstrap: twoAccountBootstrap,
        syncNotifier: syncNotifier,
      );

      await tester.tap(find.text('Create new card'));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('payment_link_amount_editor')),
        '0.1',
      );
      await tester.pump(const Duration(milliseconds: 350));
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('payment_link_amount_continue_button')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Skip message'));
      await tester.pumpAndSettle();
      expect(find.text('Create card'), findsOneWidget);

      accountNotifier.setActiveAccount('account-2');
      await tester.pump();

      final requotedAmountEditor = find.byKey(
        const ValueKey('payment_link_amount_editor'),
      );
      expect(requotedAmountEditor, findsOneWidget);
      expect(
        tester.widget<EditableText>(requotedAmountEditor).controller.text,
        '0.1',
      );
      expect(find.text('Create card'), findsNothing);
      expect(
        find.text(
          'Active account changed. Review the gift card amount and fees again.',
        ),
        findsOneWidget,
      );

      syncNotifier.emit(
        SyncState(
          accountUuid: 'account-2',
          hasAccountScopedData: true,
          isSyncComplete: true,
          percentage: 1,
          displayTargetPercentage: 1,
          spendableBalance: BigInt.from(14223000000),
          displaySpendableBalance: BigInt.from(14223000000),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('payment_link_amount_continue_button')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Skip message'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Create card'));
      await tester.pumpAndSettle();

      expect(operations.quotedAccounts, ['account-1', 'account-2']);
      expect(operations.createdFromAccounts, ['account-2']);
    },
  );

  testWidgets('hardware cancel releases a draft that finishes preparing late', (
    tester,
  ) async {
    final createCompleter = Completer<PaymentLinkHardwarePcztDraft>();
    final hardwareSigning = FakePaymentLinkHardwareSigningService(
      createCompleter: createCompleter,
    );
    await pumpPaymentLinksScreen(
      tester,
      bootstrap: hardwareBootstrap,
      hardwareSigning: hardwareSigning,
    );

    await tester.tap(find.text('Create new card'));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey('payment_link_amount_editor')),
      '0.1',
    );
    await tester.pump(const Duration(milliseconds: 350));
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(const ValueKey('payment_link_amount_continue_button')),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Skip message'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Create card'));
    await tester.pump();

    expect(find.byType(AirgappedSigningModal), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await tester.pump();
    expect(find.byType(AirgappedSigningModal), findsOneWidget);
    expect(find.text('Cancelling…'), findsOneWidget);

    createCompleter.complete(hardwareSigning.draft);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(hardwareSigning.discardedDrafts, [BigInt.one]);
    expect(find.byType(AirgappedSigningModal), findsNothing);
  });

  testWidgets('account switch cancels an open Keystone Gift Card request', (
    tester,
  ) async {
    final accountNotifier = SwitchablePaymentLinkAccountNotifier(
      twoAccountHardwareState,
    );
    final hardwareSigning = FakePaymentLinkHardwareSigningService();
    await pumpPaymentLinksScreen(
      tester,
      accountNotifier: accountNotifier,
      bootstrap: twoAccountHardwareBootstrap,
      hardwareSigning: hardwareSigning,
    );

    await tester.tap(find.text('Create new card'));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey('payment_link_amount_editor')),
      '0.1',
    );
    await tester.pump(const Duration(milliseconds: 350));
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(const ValueKey('payment_link_amount_continue_button')),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Skip message'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Create card'));
    await tester.pumpAndSettle();

    expect(find.byType(AirgappedSigningModal), findsOneWidget);

    accountNotifier.setActiveAccount('account-2');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(find.byType(AirgappedSigningModal), findsNothing);
    expect(hardwareSigning.discardedDrafts, [BigInt.one]);
    expect(
      find.byKey(const ValueKey('payment_link_amount_editor')),
      findsOneWidget,
    );
  });

  testWidgets('account switch during a claim releases the prepared session', (
    tester,
  ) async {
    final accountNotifier = SwitchablePaymentLinkAccountNotifier();
    final operations = FakePaymentLinkOperations();
    final clipboard = FakePaymentLinkClipboard(
      text: incomingLink.toUri().toString(),
    );
    await pumpPaymentLinksScreen(
      tester,
      operations: operations,
      clipboard: clipboard,
      accountNotifier: accountNotifier,
      bootstrap: twoAccountBootstrap,
    );

    await tester.tap(find.text('Redeem a card'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Paste card link'));
    await tester.pumpAndSettle();

    expect(find.text('You\u2019ve received\na gift card!'), findsOneWidget);
    expect(operations.discardedClaimAddresses, isEmpty);

    accountNotifier.setActiveAccount('account-2');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(find.text('You\u2019ve received\na gift card!'), findsNothing);
    expect(find.text('Paste card link'), findsOneWidget);
    expect(operations.discardedClaimAddresses, [incomingLink.address]);
    expect(find.textContaining('Active account changed.'), findsOneWidget);
  });

  testWidgets(
    'account switch during claim preparation releases the prepared session',
    (tester) async {
      final accountNotifier = SwitchablePaymentLinkAccountNotifier();
      final prepareClaimGate = Completer<void>();
      final operations = FakePaymentLinkOperations(
        prepareClaimGates: {1: prepareClaimGate},
      );
      final clipboard = FakePaymentLinkClipboard(
        text: incomingLink.toUri().toString(),
      );
      await pumpPaymentLinksScreen(
        tester,
        operations: operations,
        clipboard: clipboard,
        accountNotifier: accountNotifier,
        bootstrap: twoAccountBootstrap,
      );

      await tester.tap(find.text('Redeem a card'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Paste card link'));
      await tester.pump();

      accountNotifier.setActiveAccount('account-2');
      await tester.pump();

      prepareClaimGate.complete();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      expect(find.text('You\u2019ve received\na gift card!'), findsNothing);
      expect(find.text('Paste card link'), findsOneWidget);
      expect(operations.discardedClaimAddresses, [incomingLink.address]);
      expect(find.textContaining('Active account changed.'), findsOneWidget);
    },
  );

  testWidgets(
    'account switch during a waiting claim preparation discards a new Card preview',
    (tester) async {
      final accountNotifier = SwitchablePaymentLinkAccountNotifier();
      final prepareClaimGate = Completer<void>();
      final operations = FakePaymentLinkOperations(
        prepareClaimGates: {1: prepareClaimGate},
        waitingForFundingConfirmations: true,
        fundingConfirmationCount: 0,
      );
      final clipboard = FakePaymentLinkClipboard(
        text: incomingLink.toUri().toString(),
      );
      await pumpPaymentLinksScreen(
        tester,
        operations: operations,
        clipboard: clipboard,
        accountNotifier: accountNotifier,
        bootstrap: twoAccountBootstrap,
      );

      await tester.tap(find.text('Redeem a card'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Paste card link'));
      await tester.pump();

      accountNotifier.setActiveAccount('account-2');
      await tester.pump();

      prepareClaimGate.complete();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      expect(operations.retainedClaimAddresses, isEmpty);
      expect(operations.discardedClaimAddresses, [incomingLink.address]);
      expect(find.textContaining('Active account changed.'), findsOneWidget);
    },
  );

  testWidgets(
    'account switch while waiting for confirmations discards a new Card preview',
    (tester) async {
      final accountNotifier = SwitchablePaymentLinkAccountNotifier();
      final operations = FakePaymentLinkOperations(
        waitingForFundingConfirmations: true,
        fundingConfirmationCount: 0,
      );
      final clipboard = FakePaymentLinkClipboard(
        text: incomingLink.toUri().toString(),
      );
      await pumpPaymentLinksScreen(
        tester,
        operations: operations,
        clipboard: clipboard,
        accountNotifier: accountNotifier,
        bootstrap: twoAccountBootstrap,
      );

      await tester.tap(find.text('Redeem a card'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Paste card link'));
      await tester.pumpAndSettle();

      expect(
        find.text('Your gift will be ready to claim shortly.'),
        findsOneWidget,
      );

      accountNotifier.setActiveAccount('account-2');
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      expect(operations.retainedClaimAddresses, isEmpty);
      expect(operations.discardedClaimAddresses, [incomingLink.address]);
      expect(find.textContaining('Active account changed.'), findsOneWidget);
    },
  );

  testWidgets('a confirmation refresh does not delete a retained claim', (
    tester,
  ) async {
    final refreshGate = Completer<void>();
    final operations = FakePaymentLinkOperations(
      receivedRecords: [PaymentLinkReceivedRecord.fromLink(incomingLink)],
      prepareClaimGates: {2: refreshGate},
      waitingForFundingConfirmations: true,
      fundingConfirmationCount: 0,
    );
    final clipboard = FakePaymentLinkClipboard(
      text: incomingLink.toUri().toString(),
    );
    await pumpPaymentLinksScreen(
      tester,
      operations: operations,
      clipboard: clipboard,
    );

    await tester.tap(find.text('Redeem a card'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Paste card link'));
    await tester.pumpAndSettle();

    await tester.pump(const Duration(seconds: 10));
    expect(operations.preparedLinks, hasLength(2));

    await tester.tap(find.widgetWithText(AppBackLink, 'Home'));
    await tester.pumpAndSettle();

    refreshGate.complete();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(operations.retainedClaimAddresses, [incomingLink.address]);
    expect(operations.discardedClaimAddresses, isEmpty);
  });

  testWidgets('route dispose discards a new confirmation-wait preview', (
    tester,
  ) async {
    final operations = FakePaymentLinkOperations(
      waitingForFundingConfirmations: true,
      fundingConfirmationCount: 0,
    );
    final clipboard = FakePaymentLinkClipboard(
      text: incomingLink.toUri().toString(),
    );
    await pumpPaymentLinksScreen(
      tester,
      operations: operations,
      clipboard: clipboard,
    );

    await tester.tap(find.text('Redeem a card'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Paste card link'));
    await tester.pumpAndSettle();

    GoRouter.of(
      tester.element(
        find.byKey(const ValueKey('payment_links_desktop_screen')),
      ),
    ).go('/home');
    await tester.pumpAndSettle();

    expect(operations.retainedClaimAddresses, isEmpty);
    expect(operations.discardedClaimAddresses, [incomingLink.address]);
  });

  testWidgets('route dispose keeps a preview of a listed Received Card', (
    tester,
  ) async {
    final operations = FakePaymentLinkOperations(
      receivedRecords: [
        PaymentLinkReceivedRecord.fromLink(
          incomingLink,
          updatedAt: DateTime.utc(2026, 8, 6),
        ),
      ],
    );
    final clipboard = FakePaymentLinkClipboard(
      text: incomingLink.toUri().toString(),
    );
    await pumpPaymentLinksScreen(
      tester,
      operations: operations,
      clipboard: clipboard,
    );

    await tester.tap(find.text('Redeem a card'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Paste card link'));
    await tester.pumpAndSettle();

    GoRouter.of(
      tester.element(
        find.byKey(const ValueKey('payment_links_desktop_screen')),
      ),
    ).go('/home');
    await tester.pumpAndSettle();

    expect(operations.retainedClaimAddresses, [incomingLink.address]);
    expect(operations.discardedClaimAddresses, isEmpty);
  });

  testWidgets('route dispose releases a claimable preview', (tester) async {
    final operations = FakePaymentLinkOperations();
    final clipboard = FakePaymentLinkClipboard(
      text: incomingLink.toUri().toString(),
    );
    await pumpPaymentLinksScreen(
      tester,
      operations: operations,
      clipboard: clipboard,
    );

    await tester.tap(find.text('Redeem a card'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Paste card link'));
    await tester.pumpAndSettle();

    GoRouter.of(
      tester.element(
        find.byKey(const ValueKey('payment_links_desktop_screen')),
      ),
    ).go('/home');
    await tester.pumpAndSettle();

    expect(operations.discardedClaimAddresses, [incomingLink.address]);
    expect(operations.retainedClaimAddresses, isEmpty);
  });

  testWidgets('created Cards list only the accounts that funded them', (
    tester,
  ) async {
    final accountNotifier = SwitchablePaymentLinkAccountNotifier();
    final operations = FakePaymentLinkOperations(
      records: [fundedRecovery, otherAccountRecovery, unknownOriginRecovery],
    );
    await pumpPaymentLinksScreen(
      tester,
      operations: operations,
      accountNotifier: accountNotifier,
      bootstrap: twoAccountBootstrap,
    );

    expect(
      find.byKey(ValueKey('payment_link_recovery_${incomingLink.address}')),
      findsOneWidget,
    );
    expect(
      find.byKey(ValueKey('payment_link_recovery_${otherAccountLink.address}')),
      findsNothing,
    );
    expect(
      find.byKey(
        ValueKey('payment_link_recovery_${unknownOriginLink.address}'),
      ),
      findsOneWidget,
    );

    accountNotifier.setActiveAccount('account-2');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(
      find.byKey(ValueKey('payment_link_recovery_${incomingLink.address}')),
      findsNothing,
    );
    expect(
      find.byKey(ValueKey('payment_link_recovery_${otherAccountLink.address}')),
      findsOneWidget,
    );
    expect(
      find.byKey(
        ValueKey('payment_link_recovery_${unknownOriginLink.address}'),
      ),
      findsOneWidget,
    );
  });

  testWidgets('an account switch mid-send keeps the metadata retry on screen', (
    tester,
  ) async {
    final accountNotifier = SwitchablePaymentLinkAccountNotifier();
    final fundingGate = Completer<void>();
    final operations = FakePaymentLinkOperations(
      createFundedLinkGate: fundingGate,
      fundingMetadataSavedOnCreate: false,
    );
    await pumpPaymentLinksScreen(
      tester,
      operations: operations,
      accountNotifier: accountNotifier,
      bootstrap: twoAccountBootstrap,
    );

    await tester.tap(find.text('Create new card'));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey('payment_link_amount_editor')),
      '0.1',
    );
    await tester.pump(const Duration(milliseconds: 350));
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(const ValueKey('payment_link_amount_continue_button')),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Skip message'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Create card'));
    await tester.pump();

    accountNotifier.setActiveAccount('account-2');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(
      find.byKey(const ValueKey('payment_link_amount_editor')),
      findsOneWidget,
    );

    fundingGate.complete();
    await tester.pumpAndSettle();

    expect(find.text('Try saving again'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('payment_link_amount_editor')),
      findsNothing,
    );

    await tester.tap(find.text('Try saving again'));
    await tester.pumpAndSettle();

    expect(operations.fundingMetadataRetries, 1);
    expect(operations.createdAmounts, [BigInt.from(10000000)]);
  });

  testWidgets('an account switch leaves the metadata retry reachable', (
    tester,
  ) async {
    final accountNotifier = SwitchablePaymentLinkAccountNotifier();
    final operations = FakePaymentLinkOperations(
      fundingMetadataSavedOnCreate: false,
    );
    await pumpPaymentLinksScreen(
      tester,
      operations: operations,
      accountNotifier: accountNotifier,
      bootstrap: twoAccountBootstrap,
    );

    await tester.tap(find.text('Create new card'));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey('payment_link_amount_editor')),
      '0.1',
    );
    await tester.pump(const Duration(milliseconds: 350));
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(const ValueKey('payment_link_amount_continue_button')),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Skip message'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Create card'));
    await tester.pumpAndSettle();

    expect(find.text('Try saving again'), findsOneWidget);

    accountNotifier.setActiveAccount('account-2');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(find.text('Try saving again'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('payment_link_amount_editor')),
      findsNothing,
    );

    await tester.tap(find.text('Try saving again'));
    await tester.pumpAndSettle();

    expect(operations.fundingMetadataRetries, 1);
  });

  testWidgets('enables manual redeem intake', (tester) async {
    final operations = FakePaymentLinkOperations();
    final clipboard = FakePaymentLinkClipboard(
      text: incomingLink.toUri().toString(),
    );
    await pumpPaymentLinksScreen(
      tester,
      operations: operations,
      clipboard: clipboard,
    );

    await tester.tap(find.text('Redeem a card'));
    await tester.pumpAndSettle();

    final pasteButton = tester.widget<AppButton>(
      find
          .ancestor(
            of: find.text('Paste card link'),
            matching: find.byType(AppButton),
          )
          .first,
    );
    expect(pasteButton.onPressed, isNotNull);

    await tester.tap(find.text('Paste card link'));
    await tester.pumpAndSettle();

    expect(find.text('You’ve received\na gift card!'), findsOneWidget);
    expect(find.text('4.45'), findsOneWidget);
    expect(find.text('Message attached.'), findsOneWidget);
    expect(find.text('Congratulations!'), findsNothing);

    await tester.tap(find.bySemanticsLabel('Reveal gift card message'));
    await tester.pumpAndSettle();

    expect(find.text('Congratulations!'), findsOneWidget);
  });

  testWidgets('pastes the clipboard Card without consuming a queued link', (
    tester,
  ) async {
    final operations = FakePaymentLinkOperations();
    final clipboardRead = Completer<String?>();
    final clipboard = FakePaymentLinkClipboard(readCompleter: clipboardRead);
    await pumpPaymentLinksScreen(
      tester,
      operations: operations,
      clipboard: clipboard,
    );
    final container = ProviderScope.containerOf(
      tester.element(find.byType(MaterialApp)),
    );

    await tester.tap(find.text('Redeem a card'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Paste card link'));
    await tester.pump();

    container
        .read(paymentLinkIntakeProvider.notifier)
        .receive(incomingLink.toUri().toString());
    clipboardRead.complete(secondIncomingLink.toUri().toString());
    await tester.pumpAndSettle();

    expect(operations.preparedLinks.single.address, secondIncomingLink.address);
    expect(
      container
          .read(paymentLinkIntakeProvider)
          .pendingLink
          ?.hasSameCanonicalPayload(incomingLink),
      isTrue,
    );
  });

  testWidgets('confirms before checking a Gift Card with a long scan', (
    tester,
  ) async {
    final operations = FakePaymentLinkOperations(
      longSyncConfirmationRequired: true,
    );
    final clipboard = FakePaymentLinkClipboard(
      text: incomingLink.toUri().toString(),
    );
    await pumpPaymentLinksScreen(
      tester,
      operations: operations,
      clipboard: clipboard,
    );

    await tester.tap(find.text('Redeem a card'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Paste card link'));
    await tester.pumpAndSettle();

    expect(find.text('This gift card may take a while'), findsOneWidget);
    expect(
      find.text(
        'Vizor needs to scan more history than usual before it can verify the '
        'balance. This is safe, but it may take a long time.',
      ),
      findsOneWidget,
    );
    expect(operations.allowLongSyncCalls, [isFalse]);

    await tester.tap(find.text('Go back'));
    await tester.pumpAndSettle();

    expect(find.text('This gift card may take a while'), findsNothing);
    expect(find.text('Paste card link'), findsOneWidget);

    await tester.tap(find.text('Paste card link'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Check gift card'));
    await tester.pumpAndSettle();

    expect(operations.allowLongSyncCalls, [isFalse, isFalse, isTrue]);
    expect(find.text('You’ve received\na gift card!'), findsOneWidget);
  });

  testWidgets('declining the long scan warning does not save a new Card', (
    tester,
  ) async {
    final operations = FakePaymentLinkOperations(
      longSyncConfirmationRequired: true,
    );
    final clipboard = FakePaymentLinkClipboard(
      text: incomingLink.toUri().toString(),
    );
    await pumpPaymentLinksScreen(
      tester,
      operations: operations,
      clipboard: clipboard,
    );

    await tester.tap(find.text('Redeem a card'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Paste card link'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Go back'));
    await tester.pumpAndSettle();

    expect(operations.keptLinkAddresses, isEmpty);
    expect(operations.receivedRecords, isEmpty);
  });

  testWidgets('a failed preview can be retried without saving a new Card', (
    tester,
  ) async {
    final operations = FakePaymentLinkOperations(prepareClaimFailures: 1);
    final clipboard = FakePaymentLinkClipboard(
      text: incomingLink.toUri().toString(),
    );
    await pumpPaymentLinksScreen(
      tester,
      operations: operations,
      clipboard: clipboard,
    );

    await tester.tap(find.text('Redeem a card'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Paste card link'));
    await tester.pumpAndSettle();

    expect(find.text('Try again'), findsOneWidget);
    expect(operations.keptLinkAddresses, isEmpty);
    expect(operations.receivedRecords, isEmpty);
  });

  testWidgets('routes an accepted incoming payment link and claims it', (
    tester,
  ) async {
    final operations = FakePaymentLinkOperations();
    await pumpPaymentLinksScreen(
      tester,
      operations: operations,
      bootstrap: homeBootstrap,
    );
    final container = ProviderScope.containerOf(
      tester.element(find.byType(MaterialApp)),
    );

    container
        .read(paymentLinkIntakeProvider.notifier)
        .receive(incomingLink.toUri().toString());
    await tester.pumpAndSettle();

    expect(find.text('You’ve received\na gift card!'), findsOneWidget);
    expect(find.text('4.45'), findsOneWidget);
    expect(operations.receivedRecords, isEmpty);
    expect(
      find.byKey(const ValueKey('payment_link_received_u1paymentlinkaddress')),
      findsNothing,
    );

    await tester.tap(find.text('Claim the gift card'));
    await tester.pump(const Duration(milliseconds: 250));

    expect(operations.claimedLinks.map((link) => link.toUri().toString()), [
      incomingLink.toUri().toString(),
    ]);
    expect(find.text('Gift claim submitted'), findsOneWidget);
    expect(find.text('Receiving…'), findsOneWidget);
  });

  testWidgets('defers an incoming Gift Card while another card is being made', (
    tester,
  ) async {
    final operations = FakePaymentLinkOperations();
    await pumpPaymentLinksScreen(tester, operations: operations);
    final container = ProviderScope.containerOf(
      tester.element(find.byType(MaterialApp)),
    );

    await tester.tap(find.text('Create new card'));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('payment_link_amount_editor')),
      findsOneWidget,
    );

    container
        .read(paymentLinkIntakeProvider.notifier)
        .receive(incomingLink.toUri().toString());
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    expect(
      find.byKey(const ValueKey('payment_link_amount_editor')),
      findsOneWidget,
    );
    expect(
      find.text(IncomingLinkNotice.giftBusy.text(testL10n)),
      findsOneWidget,
    );
    expect(operations.allowLongSyncCalls, isEmpty);
    expect(container.read(paymentLinkIntakeProvider).pendingLink, isNotNull);

    await tester.tap(find.text('Home').last);
    await tester.pumpAndSettle();

    expect(operations.allowLongSyncCalls, [isFalse]);
    expect(find.text('You’ve received\na gift card!'), findsOneWidget);
  });

  testWidgets('retries an incoming link without requiring the clipboard', (
    tester,
  ) async {
    final operations = FakePaymentLinkOperations(prepareClaimFailures: 1);
    await pumpPaymentLinksScreen(
      tester,
      operations: operations,
      bootstrap: homeBootstrap,
    );
    final container = ProviderScope.containerOf(
      tester.element(find.byType(MaterialApp)),
    );

    container
        .read(paymentLinkIntakeProvider.notifier)
        .receive(incomingLink.toUri().toString());
    await tester.pumpAndSettle();

    expect(find.text('Try again'), findsOneWidget);
    expect(
      find.text('Card balance could not be checked. Try again.'),
      findsOneWidget,
    );
    expect(operations.allowLongSyncCalls, [isFalse]);

    await tester.tap(find.text('Try again'));
    await tester.pumpAndSettle();

    expect(operations.allowLongSyncCalls, [isFalse, isFalse]);
    expect(find.text('You’ve received\na gift card!'), findsOneWidget);
  });

  testWidgets('names the network when a pasted card is for another network', (
    tester,
  ) async {
    final operations = FakePaymentLinkOperations(
      prepareClaimError: const PaymentLinkNetworkMismatchException(
        linkNetwork: 'test',
        walletNetwork: 'main',
      ),
    );
    final clipboard = FakePaymentLinkClipboard(
      text: incomingLink.toUri().toString(),
    );
    await pumpPaymentLinksScreen(
      tester,
      operations: operations,
      clipboard: clipboard,
    );

    await tester.tap(find.text('Redeem a card'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Paste card link'));
    await tester.pumpAndSettle();

    expect(
      find.text('This gift card is for a different Zcash network.'),
      findsOneWidget,
    );
    expect(
      find.text('Card balance could not be checked. Try again.'),
      findsNothing,
    );
    // A different network never resolves itself, so no retry is offered.
    expect(find.text('Try again'), findsNothing);
    expect(find.text('Paste card link'), findsOneWidget);
  });

  testWidgets('discards a previous claim wallet when its identity changes', (
    tester,
  ) async {
    final operations = FakePaymentLinkOperations();
    await pumpPaymentLinksScreen(
      tester,
      operations: operations,
      bootstrap: homeBootstrap,
    );
    final container = ProviderScope.containerOf(
      tester.element(find.byType(MaterialApp)),
    );

    container
        .read(paymentLinkIntakeProvider.notifier)
        .receive(incomingLink.toUri().toString());
    await tester.pumpAndSettle();
    await tester.tap(find.text('Cards'));
    await tester.pumpAndSettle();

    final differentBirthdayLink = VizorPaymentLink(
      network: incomingLink.network,
      address: incomingLink.address,
      amountZatoshi: incomingLink.amountZatoshi,
      mnemonic: incomingLink.mnemonic,
      birthdayHeight: incomingLink.birthdayHeight - 1,
      label: incomingLink.label,
      createdAt: incomingLink.createdAt,
      presentation: incomingLink.presentation,
    );
    container
        .read(paymentLinkIntakeProvider.notifier)
        .receive(differentBirthdayLink.toUri().toString());
    await tester.pumpAndSettle();

    expect(operations.allowLongSyncCalls, [isFalse, isFalse]);
    expect(operations.discardedClaimAddresses, [incomingLink.address]);
    expect(find.text('You’ve received\na gift card!'), findsOneWidget);
  });

  testWidgets('reopening a completed Card discards its inspection wallet', (
    tester,
  ) async {
    final operations = FakePaymentLinkOperations(
      receivedRecords: [
        PaymentLinkReceivedRecord.fromLink(incomingLink).copyWith(
          status: PaymentLinkReceivedStatus.received,
          claimLink: null,
          destinationAccountUuid: 'account-1',
          claimTxids: 'claim-tx',
          claimSubmittedAt: DateTime.utc(2026, 10, 1),
        ),
      ],
      claimable: false,
    );
    await pumpPaymentLinksScreen(tester, operations: operations);
    final container = ProviderScope.containerOf(
      tester.element(find.byType(MaterialApp)),
    );

    container
        .read(paymentLinkIntakeProvider.notifier)
        .receive(incomingLink.toUri().toString());
    await tester.pumpAndSettle();

    expect(operations.discardedClaimAddresses, [incomingLink.address]);
    expect(operations.retainedClaimAddresses, isEmpty);
    expect(
      operations.receivedRecords.single.status,
      PaymentLinkReceivedStatus.received,
    );
    expect(operations.receivedRecords.single.claimTxids, 'claim-tx');
    expect(tester.takeException(), isNull);
  });

  testWidgets('does not reopen an in-flight received Gift Card', (
    tester,
  ) async {
    final operations = FakePaymentLinkOperations(
      receivedRecords: [
        PaymentLinkReceivedRecord(
          claimSubmittedAt: DateTime.utc(2026, 8, 28),
          network: incomingLink.network,
          address: incomingLink.address,
          amountZatoshi: incomingLink.amountZatoshi,
          createdAt: incomingLink.createdAt,
          artworkId: incomingLink.presentation?.artworkId,
          message: incomingLink.presentation?.message,
          status: PaymentLinkReceivedStatus.submitting,
          claimLink: incomingLink,
          destinationAccountUuid: 'account-1',
          claimTxids: null,
          updatedAt: DateTime.utc(2026, 8, 6, 2),
        ),
      ],
      prepareClaimError: const PaymentLinkClaimInFlightException(),
    );
    await pumpPaymentLinksScreen(
      tester,
      operations: operations,
      bootstrap: homeBootstrap,
    );
    final container = ProviderScope.containerOf(
      tester.element(find.byType(MaterialApp)),
    );

    container
        .read(paymentLinkIntakeProvider.notifier)
        .receive(incomingLink.toUri().toString());
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pump();

    expect(
      find.text('This gift card is already being received.'),
      findsOneWidget,
    );
    expect(find.text('Checking result'), findsOneWidget);
    expect(operations.discardedClaimAddresses, isEmpty);
  });

  for (final status in [
    PaymentLinkReceivedStatus.submitting,
    PaymentLinkReceivedStatus.receiving,
  ]) {
    for (final queuedTogether in [false, true]) {
      testWidgets(
        'opens the next Gift Card after an in-flight duplicate '
        '(${status.name}, ${queuedTogether ? 'queued together' : 'arrives later'})',
        (tester) async {
          final operations = FakePaymentLinkOperations(
            receivedRecords: [
              PaymentLinkReceivedRecord(
                claimSubmittedAt: DateTime.utc(2026, 8, 28),
                network: incomingLink.network,
                address: incomingLink.address,
                amountZatoshi: incomingLink.amountZatoshi,
                createdAt: incomingLink.createdAt,
                artworkId: incomingLink.presentation?.artworkId,
                message: incomingLink.presentation?.message,
                status: status,
                claimLink: incomingLink,
                destinationAccountUuid: 'account-1',
                claimTxids: status == PaymentLinkReceivedStatus.receiving
                    ? 'existing-claim-tx'
                    : null,
                updatedAt: DateTime.utc(2026, 8, 28),
              ),
            ],
          );
          await pumpPaymentLinksScreen(
            tester,
            operations: operations,
            bootstrap: homeBootstrap,
          );
          final container = ProviderScope.containerOf(
            tester.element(find.byType(MaterialApp)),
          );
          final intake = container.read(paymentLinkIntakeProvider.notifier);

          expect(
            intake.receive(incomingLink.toUri().toString()),
            PaymentLinkIntakeResult.accepted,
          );
          if (!queuedTogether) {
            await tester.pump();
            await tester.pump(const Duration(milliseconds: 500));
            await tester.pump();
            expect(operations.preparedLinks, isEmpty);
          }
          expect(
            intake.receive(secondIncomingLink.toUri().toString()),
            PaymentLinkIntakeResult.accepted,
          );
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 500));
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 500));
          await tester.pump();

          expect(operations.preparedLinks, hasLength(1));
          expect(
            operations.preparedLinks.single.hasSameCanonicalPayload(
              secondIncomingLink,
            ),
            isTrue,
          );
          expect(
            container.read(paymentLinkIntakeProvider).pendingLinks,
            isEmpty,
          );
          expect(operations.discardedClaimAddresses, isEmpty);
          expect(tester.takeException(), isNull);
        },
      );
    }
  }

  testWidgets(
    'loads Created and Received in parallel before consuming an incoming link',
    (tester) async {
      final createdLoadGate = Completer<void>();
      final receivedLoadGate = Completer<void>();
      final operations = FakePaymentLinkOperations(
        createdLoadGate: createdLoadGate,
        receivedLoadGate: receivedLoadGate,
      );
      await pumpPaymentLinksScreen(
        tester,
        operations: operations,
        bootstrap: homeBootstrap,
      );
      final container = ProviderScope.containerOf(
        tester.element(find.byType(MaterialApp)),
      );

      container
          .read(paymentLinkIntakeProvider.notifier)
          .receive(incomingLink.toUri().toString());
      for (var i = 0; i < 20 && operations.localCreatedLoadCalls == 0; i++) {
        await tester.pump(const Duration(milliseconds: 10));
      }

      expect(operations.localCreatedLoadCalls, 1);
      // App-level recovery and the route's initial snapshot both begin before
      // intake is consumed; neither waits for the Created-card load.
      expect(operations.receivedLoadCalls, greaterThanOrEqualTo(2));
      expect(operations.allowLongSyncCalls, isEmpty);

      createdLoadGate.complete();
      await tester.pump();
      expect(operations.allowLongSyncCalls, isEmpty);

      receivedLoadGate.complete();
      await tester.pumpAndSettle();

      expect(operations.allowLongSyncCalls, [isFalse]);
      expect(find.text('You’ve received\na gift card!'), findsOneWidget);
    },
  );

  testWidgets('retries a transient Received load before showing an error', (
    tester,
  ) async {
    final operations = FakePaymentLinkOperations(receivedLoadFailures: 1);

    await pumpPaymentLinksScreen(tester, operations: operations);
    await tester.pumpAndSettle();

    expect(operations.receivedLoadCalls, greaterThanOrEqualTo(2));
    expect(find.text('Received gift cards could not be loaded.'), findsNothing);
  });

  testWidgets('shows selected artwork and Receiving while claim is pending', (
    tester,
  ) async {
    final claimCompleter = Completer<PaymentLinkClaimResult>();
    final operations = FakePaymentLinkOperations(
      claimCompleter: claimCompleter,
    );
    await pumpPaymentLinksScreen(
      tester,
      operations: operations,
      bootstrap: homeBootstrap,
    );
    final container = ProviderScope.containerOf(
      tester.element(find.byType(MaterialApp)),
    );

    container
        .read(paymentLinkIntakeProvider.notifier)
        .receive(incomingLink.toUri().toString());
    await tester.pumpAndSettle();

    expect(
      tester
          .widget<PaymentLinkGiftCard>(find.byType(PaymentLinkGiftCard))
          .artwork,
      PaymentLinkCardArtwork.ruby,
    );

    await tester.tap(find.text('Claim the gift card'));
    await tester.pump();

    expect(find.text('Receiving…'), findsOneWidget);
    expect(find.text('Received'), findsWidgets);
    expect(find.text('You’ve received\na gift card!'), findsNothing);
    final receivedRow = find.byKey(
      const ValueKey('payment_link_received_u1paymentlinkaddress'),
    );
    expect(
      find.descendant(
        of: receivedRow,
        matching: find.byWidgetPredicate(
          (widget) => widget is AppIcon && widget.name == AppIcons.loader,
        ),
      ),
      findsOneWidget,
    );
    final receivedThumbnail = tester.widget<Image>(
      find.descendant(of: receivedRow, matching: find.byType(Image)).first,
    );
    expect(
      (receivedThumbnail.image as AssetImage).assetName,
      PaymentLinkCardArtwork.ruby.assetPath,
    );

    claimCompleter.complete(broadcastedClaimResult);
    await tester.pump(const Duration(milliseconds: 250));

    expect(find.text('Receiving…'), findsOneWidget);
    expect(find.text('Gift claim submitted'), findsOneWidget);

    operations.receivedClaimStatuses[incomingLink.address] =
        PaymentLinkReceivedStatus.received;
    await tester.pump(const Duration(seconds: 10));
    await tester.pumpAndSettle();

    expect(find.text('Receiving…'), findsNothing);
    expect(find.text('Received'), findsWidgets);
    expect(
      find.descendant(
        of: receivedRow,
        matching: find.byWidgetPredicate(
          (widget) => widget is AppIcon && widget.name == AppIcons.loader,
        ),
      ),
      findsNothing,
    );
    expect(operations.receivedRecords.single.claimLink, isNull);
  });

  testWidgets('restores an in-flight received Card after the screen restarts', (
    tester,
  ) async {
    final operations = FakePaymentLinkOperations();
    await pumpPaymentLinksScreen(
      tester,
      operations: operations,
      bootstrap: homeBootstrap,
    );
    final container = ProviderScope.containerOf(
      tester.element(find.byType(MaterialApp)),
    );

    container
        .read(paymentLinkIntakeProvider.notifier)
        .receive(incomingLink.toUri().toString());
    await tester.pumpAndSettle();
    await tester.tap(find.text('Claim the gift card'));
    await tester.pump(const Duration(milliseconds: 250));

    expect(operations.receivedRecords.single.claimTxids, 'claim-txid');
    expect(find.text('Receiving…'), findsOneWidget);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    await pumpPaymentLinksScreen(tester, operations: operations);
    await tester.tap(find.text('Received').first);
    await tester.pump(const Duration(milliseconds: 250));

    expect(find.text('Receiving…'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('payment_link_received_u1paymentlinkaddress')),
      findsOneWidget,
    );
  });

  testWidgets('keeps a pending broadcast in Receiving state', (tester) async {
    final claimCompleter = Completer<PaymentLinkClaimResult>();
    final operations = FakePaymentLinkOperations(
      claimCompleter: claimCompleter,
    );
    await pumpPaymentLinksScreen(
      tester,
      operations: operations,
      bootstrap: homeBootstrap,
    );
    final container = ProviderScope.containerOf(
      tester.element(find.byType(MaterialApp)),
    );

    container
        .read(paymentLinkIntakeProvider.notifier)
        .receive(incomingLink.toUri().toString());
    await tester.pumpAndSettle();
    await tester.tap(find.text('Claim the gift card'));
    await tester.pump();

    claimCompleter.complete(
      const PaymentLinkClaimResult(
        txids: 'pending-claim-txid',
        status: PaymentLinkClaimBroadcastStatus.pendingBroadcast,
      ),
    );
    await tester.pump(const Duration(milliseconds: 250));

    expect(find.text('Checking result'), findsOneWidget);
    expect(
      find.text('Claim result is not confirmed. Check its status.'),
      findsOneWidget,
    );
    expect(find.text('Gift claimed'), findsNothing);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    expect(operations.discardedClaimAddresses, isEmpty);
  });

  testWidgets('keeps the claim database while submission is in flight', (
    tester,
  ) async {
    final claimCompleter = Completer<PaymentLinkClaimResult>();
    final operations = FakePaymentLinkOperations(
      claimCompleter: claimCompleter,
    );
    await pumpPaymentLinksScreen(
      tester,
      operations: operations,
      bootstrap: homeBootstrap,
    );
    final container = ProviderScope.containerOf(
      tester.element(find.byType(MaterialApp)),
    );

    container
        .read(paymentLinkIntakeProvider.notifier)
        .receive(incomingLink.toUri().toString());
    await tester.pumpAndSettle();
    await tester.tap(find.text('Claim the gift card'));
    await tester.pump();

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();

    expect(operations.discardedClaimAddresses, isEmpty);

    claimCompleter.complete(
      const PaymentLinkClaimResult(
        txids: 'pending-claim-txid',
        status: PaymentLinkClaimBroadcastStatus.pendingBroadcast,
      ),
    );
    await tester.pump(const Duration(milliseconds: 250));

    expect(operations.discardedClaimAddresses, isEmpty);
  });

  testWidgets('prepares a second Gift Card while the first claim broadcasts', (
    tester,
  ) async {
    final firstClaim = Completer<PaymentLinkClaimResult>();
    final secondClaim = Completer<PaymentLinkClaimResult>();
    final operations = FakePaymentLinkOperations(
      claimCompleters: {
        incomingLink.address: firstClaim,
        secondIncomingLink.address: secondClaim,
      },
    );
    await pumpPaymentLinksScreen(
      tester,
      operations: operations,
      bootstrap: homeBootstrap,
    );
    final container = ProviderScope.containerOf(
      tester.element(find.byType(MaterialApp)),
    );

    container
        .read(paymentLinkIntakeProvider.notifier)
        .receive(incomingLink.toUri().toString());
    await tester.pumpAndSettle();
    await tester.tap(find.text('Claim the gift card'));
    await tester.pump();
    expect(operations.claimedLinks.map((link) => link.address), [
      incomingLink.address,
    ]);

    container
        .read(paymentLinkIntakeProvider.notifier)
        .receive(secondIncomingLink.toUri().toString());
    await tester.pumpAndSettle();
    expect(find.text('You’ve received\na gift card!'), findsOneWidget);
    await tester.tap(find.text('Claim the gift card'));
    await tester.pump();

    expect(operations.claimedLinks.map((link) => link.address), [
      incomingLink.address,
      secondIncomingLink.address,
    ]);
    firstClaim.complete(broadcastedClaimResult);
    secondClaim.complete(broadcastedClaimResult);
    await tester.pump();
  });

  testWidgets('does not reopen a Gift Card whose claim is submitting', (
    tester,
  ) async {
    final claim = Completer<PaymentLinkClaimResult>();
    final operations = FakePaymentLinkOperations(claimCompleter: claim);
    await pumpPaymentLinksScreen(
      tester,
      operations: operations,
      bootstrap: homeBootstrap,
    );
    final container = ProviderScope.containerOf(
      tester.element(find.byType(MaterialApp)),
    );

    container
        .read(paymentLinkIntakeProvider.notifier)
        .receive(incomingLink.toUri().toString());
    await tester.pumpAndSettle();
    await tester.tap(find.text('Claim the gift card'));
    await tester.pump();

    container
        .read(paymentLinkIntakeProvider.notifier)
        .receive(incomingLink.toUri().toString());
    await tester.pump(const Duration(milliseconds: 250));

    expect(operations.allowLongSyncCalls, [isFalse]);
    expect(operations.claimedLinks, hasLength(1));
    claim.complete(broadcastedClaimResult);
    await tester.pump();
  });

  testWidgets('returns a failed claim to an actionable Received card', (
    tester,
  ) async {
    final claimCompleter = Completer<PaymentLinkClaimResult>();
    final operations = FakePaymentLinkOperations(
      claimCompleter: claimCompleter,
    );
    await pumpPaymentLinksScreen(
      tester,
      operations: operations,
      bootstrap: homeBootstrap,
    );
    final container = ProviderScope.containerOf(
      tester.element(find.byType(MaterialApp)),
    );

    container
        .read(paymentLinkIntakeProvider.notifier)
        .receive(incomingLink.toUri().toString());
    await tester.pumpAndSettle();
    await tester.tap(find.text('Claim the gift card'));
    await tester.pump();

    expect(find.text('Receiving…'), findsOneWidget);
    claimCompleter.completeError(StateError('claim failed'));
    await tester.pumpAndSettle();

    expect(find.text('Receiving…'), findsNothing);
    expect(find.text('Check status'), findsOneWidget);
    expect(find.textContaining('Gift card claim failed.'), findsOneWidget);
  });

  testWidgets('reopens intake when the prepared destination changed', (
    tester,
  ) async {
    final claimCompleter = Completer<PaymentLinkClaimResult>();
    final operations = FakePaymentLinkOperations(
      claimCompleter: claimCompleter,
    );
    await pumpPaymentLinksScreen(
      tester,
      operations: operations,
      bootstrap: homeBootstrap,
    );
    final container = ProviderScope.containerOf(
      tester.element(find.byType(MaterialApp)),
    );

    container
        .read(paymentLinkIntakeProvider.notifier)
        .receive(incomingLink.toUri().toString());
    await tester.pumpAndSettle();
    await tester.tap(find.text('Claim the gift card'));
    await tester.pump();

    claimCompleter.completeError(
      const PaymentLinkClaimDestinationChangedException(),
    );
    await tester.pumpAndSettle();

    expect(find.text('Paste card link'), findsOneWidget);
    expect(
      find.textContaining(
        'Receiving account changed. Open the gift card again to continue.',
      ),
      findsOneWidget,
    );
    expect(find.textContaining('Gift card claim failed.'), findsNothing);
  });

  testWidgets('copies a persisted created link without reclaim controls', (
    tester,
  ) async {
    final operations = FakePaymentLinkOperations(records: [sharedRecovery]);
    await pumpPaymentLinksScreen(tester, operations: operations);

    expect(find.text('4.45 ZEC'), findsOneWidget);
    expect(find.bySemanticsLabel('Copy gift card link'), findsOneWidget);
    expect(find.bySemanticsLabel('Show gift card QR code'), findsOneWidget);
    expect(find.text('Reclaim'), findsNothing);

    await tester.tap(find.bySemanticsLabel('Copy gift card link'));
    await tester.pumpAndSettle();
    expect(operations.sharedLinks, [incomingLink]);
  });

  testWidgets('saves the selected artwork QR image to the chosen path', (
    tester,
  ) async {
    final operations = FakePaymentLinkOperations(records: [fundedRecovery]);
    final imageSaver = FakePaymentLinkQrImageSaver();
    await pumpPaymentLinksScreen(
      tester,
      operations: operations,
      qrImageSaver: imageSaver,
    );

    await tester.tap(find.bySemanticsLabel('Show gift card QR code'));
    await tester.pumpAndSettle();

    expect(find.text('Share Gift Card'), findsOneWidget);
    final shareCard = tester.widget<PaymentLinkQrShareCard>(
      find.byType(PaymentLinkQrShareCard),
    );
    expect(shareCard.artwork, PaymentLinkCardArtwork.ruby);
    expect(shareCard.qrData, incomingLink.toShareUri().toString());

    await tester.tap(find.text('Save QR code'));
    await tester.pump();
    await tester.runAsync(() async {
      for (var attempt = 0; attempt < 50; attempt++) {
        if (imageSaver.savedImages.isNotEmpty) return;
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
    });
    await tester.pumpAndSettle();

    expect(imageSaver.savedImages, hasLength(1));
    expect(
      imageSaver.savedImages.single.take(8),
      orderedEquals(const [137, 80, 78, 71, 13, 10, 26, 10]),
    );
    expect(operations.sharedLinks, [incomingLink]);
  });

  testWidgets('received cards show only for the account they landed in, '
      'except unclaimed ones', (tester) async {
    PaymentLinkReceivedRecord record({
      required String address,
      required PaymentLinkReceivedStatus status,
      required String destinationAccountUuid,
    }) => PaymentLinkReceivedRecord(
      network: incomingLink.network,
      address: address,
      amountZatoshi: incomingLink.amountZatoshi,
      createdAt: incomingLink.createdAt,
      artworkId: incomingLink.presentation?.artworkId,
      message: incomingLink.presentation?.message,
      status: status,
      claimLink: incomingLink,
      destinationAccountUuid: destinationAccountUuid,
      claimTxids: status == PaymentLinkReceivedStatus.readyToClaim
          ? null
          : 'claim-txid',
      updatedAt: DateTime.utc(2026, 8, 6, 2),
    );
    final operations = FakePaymentLinkOperations(
      receivedRecords: [
        record(
          address: 'u1landedhere',
          status: PaymentLinkReceivedStatus.received,
          destinationAccountUuid: 'account-1',
        ),
        record(
          address: 'u1landedelsewhere',
          status: PaymentLinkReceivedStatus.received,
          destinationAccountUuid: 'account-2',
        ),
        record(
          address: 'u1stillclaimable',
          status: PaymentLinkReceivedStatus.readyToClaim,
          destinationAccountUuid: 'account-2',
        ),
      ],
    );
    await pumpPaymentLinksScreen(tester, operations: operations);

    await tester.tap(find.text('Received'));
    await tester.pumpAndSettle();

    expect(
      find.byKey(const ValueKey('payment_link_received_u1landedhere')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('payment_link_received_u1stillclaimable')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('payment_link_received_u1landedelsewhere')),
      findsNothing,
    );
  });

  testWidgets('a claim prepared after the route is gone is still discarded', (
    tester,
  ) async {
    final prepareClaimGate = Completer<void>();
    final operations = FakePaymentLinkOperations(
      prepareClaimGates: {1: prepareClaimGate},
    );
    final clipboard = FakePaymentLinkClipboard(
      text: incomingLink.toUri().toString(),
    );
    await pumpPaymentLinksScreen(
      tester,
      operations: operations,
      clipboard: clipboard,
    );

    await tester.tap(find.text('Redeem a card'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Paste card link'));
    await tester.pump();

    GoRouter.of(
      tester.element(
        find.byKey(const ValueKey('payment_links_desktop_screen')),
      ),
    ).go('/home');
    await tester.pumpAndSettle();

    prepareClaimGate.complete();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(operations.discardedClaimAddresses, [incomingLink.address]);
    expect(tester.takeException(), isNull);
  });

  testWidgets('an unavailable saved Card remains recoverable and can retry', (
    tester,
  ) async {
    final operations = FakePaymentLinkOperations(
      receivedRecords: [
        PaymentLinkReceivedRecord.fromLink(
          incomingLink,
          updatedAt: DateTime.utc(2026, 8, 6),
        ),
      ],
      claimable: false,
    );
    await pumpPaymentLinksScreen(tester, operations: operations);

    await tester.tap(find.text('Received'));
    await tester.pumpAndSettle();

    final row = find.byKey(
      ValueKey('payment_link_received_${incomingLink.address}'),
    );
    expect(row, findsOneWidget);

    await tester.tap(find.text('Claim'));
    await tester.pumpAndSettle();

    expect(
      find.text(
        'This gift card is empty, or its balance doesn’t cover the network fee.',
      ),
      findsOneWidget,
    );
    expect(operations.discardedClaimAddresses, isEmpty);
    expect(operations.retainedClaimAddresses, [incomingLink.address]);
    expect(
      operations.receivedRecords.single.claimLink?.toUri(),
      incomingLink.toUri(),
    );

    // Reopen from the list without obtaining the original link again.
    operations.claimable = true;
    await tester.tap(find.widgetWithText(AppBackLink, 'My Cards'));
    await tester.pumpAndSettle();
    expect(row, findsOneWidget);
    await tester.tap(find.text('Check status'));
    await tester.pumpAndSettle();
    expect(find.text('Claim the gift card'), findsOneWidget);
    expect(operations.preparedLinks, hasLength(2));
  });

  testWidgets('confirmation refresh keeps a saved Card when funding is absent', (
    tester,
  ) async {
    final operations = FakePaymentLinkOperations(
      receivedRecords: [PaymentLinkReceivedRecord.fromLink(incomingLink)],
      claimable: false,
      waitingForFundingConfirmations: true,
      fundingConfirmationCount: 1,
    );
    await pumpPaymentLinksScreen(tester, operations: operations);
    await tester.tap(find.text('Received'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Claim'));
    await tester.pumpAndSettle();
    expect(find.text('Wait 1:15 to claim'), findsOneWidget);

    operations.waitingForFundingConfirmations = false;
    await tester.pump(const Duration(seconds: 10));
    await tester.pumpAndSettle();
    expect(
      find.text(
        'This gift card is empty, or its balance doesn’t cover the network fee.',
      ),
      findsOneWidget,
    );
    expect(operations.discardedClaimAddresses, isEmpty);
    expect(
      operations.receivedRecords.single.claimLink?.toUri(),
      incomingLink.toUri(),
    );

    operations.claimable = true;
    await tester.tap(find.widgetWithText(AppBackLink, 'My Cards'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Check status'));
    await tester.pumpAndSettle();
    expect(find.text('Claim the gift card'), findsOneWidget);
  });

  testWidgets('shows an interrupted funding draft without reclaim controls', (
    tester,
  ) async {
    final interrupted = draftRecovery.copyWith(
      state: PaymentLinkRecoveryState.draft,
      updatedAt: draftRecovery.updatedAt,
      submittedAtHeight: 3000000,
    );
    final operations = FakePaymentLinkOperations(records: [interrupted]);
    await pumpPaymentLinksScreen(tester, operations: operations);

    expect(find.text('Funding incomplete'), findsOneWidget);
    expect(find.text('Copy link'), findsNothing);
    expect(find.text('Reclaim'), findsNothing);
  });

  testWidgets('does not show a draft that never started funding', (
    tester,
  ) async {
    final operations = FakePaymentLinkOperations(records: [draftRecovery]);
    await pumpPaymentLinksScreen(tester, operations: operations);

    expect(find.text('Funding incomplete'), findsNothing);
    expect(find.text('No Gift Cards yet'), findsOneWidget);
  });

  testWidgets('does not show an unsubmitted bulk quote as created cards', (
    tester,
  ) async {
    final links = [incomingLink, secondIncomingLink];
    final operations = FakePaymentLinkOperations(
      records: [
        for (var index = 0; index < links.length; index++)
          PaymentLinkRecoveryRecord(
            link: links[index],
            sourceAccountUuid: 'account-1',
            state: PaymentLinkRecoveryState.draft,
            updatedAt: DateTime.utc(2026, 9, 23),
            claimFeeReserveZatoshi: BigInt.from(10000),
            batchId: 'unsubmitted-quote',
            batchIndex: index + 1,
            batchCount: links.length,
          ),
      ],
    );
    await pumpPaymentLinksScreen(tester, operations: operations);

    expect(find.text('Funding incomplete'), findsNothing);
    expect(find.text('Payment status pending'), findsNothing);
    expect(find.text('No Gift Cards yet'), findsOneWidget);
  });

  testWidgets('keeps a batch visible when one member may have been submitted', (
    tester,
  ) async {
    final links = [incomingLink, secondIncomingLink];
    final records = [
      for (var index = 0; index < links.length; index++)
        PaymentLinkRecoveryRecord(
          link: links[index],
          sourceAccountUuid: 'account-1',
          state: PaymentLinkRecoveryState.draft,
          updatedAt: DateTime.utc(2026, 9, 23),
          submittedAtHeight: index == 0 ? 3000000 : null,
          claimFeeReserveZatoshi: BigInt.from(10000),
          batchId: 'uncertain-batch',
          batchIndex: index + 1,
          batchCount: links.length,
        ),
    ];
    final operations = FakePaymentLinkOperations(records: records);
    await pumpPaymentLinksScreen(tester, operations: operations);

    final row = find.byKey(
      const ValueKey('payment_link_batch_uncertain-batch'),
    );
    expect(row, findsOneWidget);
    expect(find.textContaining('Payment status pending'), findsOneWidget);

    // Only a reload reconciles an ambiguous batch; progress checks cannot.
    await tester.tap(row);
    await tester.pumpAndSettle();
    final loads = operations.createdLoadCalls;
    await tester.tap(find.text('Check status'));
    await tester.pumpAndSettle();
    expect(operations.createdLoadCalls, loads + 1);
  });

  testWidgets('mixed groups prepare a full round of selectable designs', (
    tester,
  ) async {
    final operations = FakePaymentLinkOperations();
    final batch = _FakeDesktopBatchOperations(operations);
    await pumpPaymentLinksScreen(
      tester,
      operations: operations,
      batchOperations: batch,
    );
    await tester.tap(
      find.byKey(const ValueKey('payment_link_create_batch_button')),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('payment_link_bulk_preset_20')));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey('payment_link_bulk_amount')),
      '0.1',
    );
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pumpAndSettle();
    expect(batch.lastArtworkIds, isNull);

    await tester.tap(find.byKey(const ValueKey('payment_link_bulk_mix')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Review 20 cards'));
    await tester.pumpAndSettle();
    final ids = PaymentLinkCardArtwork.selectableArtworks.map(
      (a) => a.protocolId,
    );
    expect(batch.lastArtworkIds, hasLength(20));
    expect(batch.lastArtworkIds!.take(ids.length), unorderedEquals(ids));
  });

  testWidgets('desktop creates two cards through one batch and groups them', (
    tester,
  ) async {
    final operations = FakePaymentLinkOperations();
    final batch = _FakeDesktopBatchOperations(operations);
    await pumpPaymentLinksScreen(
      tester,
      operations: operations,
      batchOperations: batch,
    );

    await tester.tap(
      find.byKey(const ValueKey('payment_link_create_batch_button')),
    );
    await tester.pumpAndSettle();
    expect(find.text('Create cards for a group'), findsOneWidget);
    final selected = expectNewCardSelection(tester);
    expect(
      find.byKey(const ValueKey('payment_link_bulk_preset_50')),
      findsOneWidget,
    );
    await tester.enterText(
      find.byKey(const ValueKey('payment_link_bulk_amount')),
      '0.1',
    );
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pumpAndSettle();
    expect(batch.preparedCounts, [2]);
    expect(batch.preparedPresentations.single.artworkId, selected.protocolId);
    expect(batch.lastArtworkIds, isNull);
    expect(
      find.byKey(const ValueKey('payment_link_bulk_available')),
      findsOneWidget,
    );
    expect(find.text('0.2005 ZEC'), findsOneWidget);
    await tester.tap(find.text('Review 2 cards'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Create 2 cards'));
    await tester.pumpAndSettle();
    expect(batch.fundCalls, 1);
    expect(operations.createdAmounts, isEmpty);
    expect(find.text('Save all links as CSV'), findsOneWidget);
    expect(find.byType(PaymentLinkBatchMemberRow), findsNWidgets(2));
    await tester.tap(find.byType(AppBackLink).last);
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('payment_link_batch_batch-test')),
      findsOneWidget,
    );
    // No card has been claimed yet.
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('payment_link_batch_batch-test')),
        matching: find.text('Ready to share'),
      ),
      findsOneWidget,
    );
    await tester.tap(
      find.byKey(const ValueKey('payment_link_batch_batch-test')),
    );
    await tester.pumpAndSettle();
    expect(find.byType(PaymentLinkBatchMemberRow), findsNWidgets(2));
    expect(find.text('Save all links as CSV'), findsOneWidget);
    await tester.tap(find.text('Save all links as CSV'));
    await tester.pumpAndSettle();
    expect(find.text('Save gift card links'), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    await tester.tap(find.bySemanticsLabel('Show QR code for card 01'));
    await tester.pumpAndSettle();
    expect(find.text('Save QR code'), findsOneWidget);
    await tester.tap(find.byType(AppBackLink).last);
    await tester.pumpAndSettle();
    expect(find.byType(PaymentLinkBatchMemberRow), findsNWidgets(2));
  });

  testWidgets('bulk quote waits for sync and survives a sync that keeps '
      'the balance', (tester) async {
    SyncState synced({required bool syncing, required int spendable}) =>
        SyncState(
          accountUuid: 'account-1',
          hasAccountScopedData: true,
          isSyncing: syncing,
          isSyncComplete: !syncing,
          percentage: syncing ? 0.7 : 1,
          displayTargetPercentage: syncing ? 0.7 : 1,
          spendableBalance: BigInt.from(spendable),
          displaySpendableBalance: BigInt.from(spendable),
        );
    final syncNotifier = FakeSyncNotifier(
      synced(syncing: true, spendable: 14223000000),
    );
    final operations = FakePaymentLinkOperations();
    final batch = _FakeDesktopBatchOperations(operations);
    await pumpPaymentLinksScreen(
      tester,
      operations: operations,
      batchOperations: batch,
      syncNotifier: syncNotifier,
    );
    await tester.tap(
      find.byKey(const ValueKey('payment_link_create_batch_button')),
    );
    await tester.pump(const Duration(milliseconds: 600));
    await tester.enterText(
      find.byKey(const ValueKey('payment_link_bulk_amount')),
      '0.1',
    );
    await tester.pump(const Duration(milliseconds: 500));
    // Syncing: the fee is pending, not an error, and nothing is prepared.
    expect(batch.preparedCounts, isEmpty);
    expect(find.text('Waiting for sync'), findsOneWidget);
    expect(find.byKey(const ValueKey('payment_link_bulk_error')), findsNothing);

    syncNotifier.emit(synced(syncing: false, spendable: 14223000000));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pump(const Duration(milliseconds: 600));
    expect(batch.preparedCounts, [2]);

    // A new block syncs without changing the balance: keep the quote.
    syncNotifier.emit(synced(syncing: true, spendable: 14223000000));
    await tester.pump();
    syncNotifier.emit(synced(syncing: false, spendable: 14223000000));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pump(const Duration(milliseconds: 600));
    expect(batch.preparedCounts, [2]);

    // The balance changed: quote again.
    syncNotifier.emit(synced(syncing: true, spendable: 14223000000));
    await tester.pump();
    syncNotifier.emit(synced(syncing: false, spendable: 13000000000));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pump(const Duration(milliseconds: 600));
    expect(batch.preparedCounts, [2, 2]);
  });

  testWidgets('bulk review saves the final shared message', (tester) async {
    final operations = FakePaymentLinkOperations();
    final batch = _FakeDesktopBatchOperations(operations);
    await pumpPaymentLinksScreen(
      tester,
      operations: operations,
      batchOperations: batch,
    );
    await tester.tap(
      find.byKey(const ValueKey('payment_link_create_batch_button')),
    );
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey('payment_link_bulk_amount')),
      '0.1',
    );
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pumpAndSettle();
    expect(batch.preparedPresentations.single.message, isEmpty);
    await tester.enterText(
      find.byKey(const ValueKey('payment_link_bulk_message')),
      'For the team',
    );
    await tester.pumpAndSettle();
    expect(batch.preparedCounts, [2]);
    await tester.tap(find.text('Review 2 cards'));
    await tester.pumpAndSettle();
    expect(batch.preparedCounts, [2, 2]);
    expect(batch.preparedPresentations.last.message, 'For the team');
    expect(find.text('Create 2 cards'), findsOneWidget);
  });

  testWidgets('a double-click on Review does not fund the group unreviewed', (
    tester,
  ) async {
    final operations = FakePaymentLinkOperations();
    final batch = _FakeDesktopBatchOperations(operations);
    await pumpPaymentLinksScreen(
      tester,
      operations: operations,
      batchOperations: batch,
    );
    await tester.tap(
      find.byKey(const ValueKey('payment_link_create_batch_button')),
    );
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey('payment_link_bulk_amount')),
      '0.1',
    );
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pumpAndSettle();

    // Review and Create share one button; the second click lands on Create.
    final primary = find.byKey(
      const ValueKey('payment_link_bulk_primary_button'),
    );
    await tester.tap(primary);
    await tester.pump(const Duration(milliseconds: 100));
    await tester.tap(primary);
    await tester.pumpAndSettle();
    expect(batch.fundCalls, 0);
    expect(find.text('Create 2 cards'), findsOneWidget);

    await tester.pump(kDoubleTapTimeout);
    await tester.tap(primary);
    await tester.pumpAndSettle();
    expect(batch.fundCalls, 1);
  });

  testWidgets('a group saved on retry can be left like any other', (
    tester,
  ) async {
    final operations = FakePaymentLinkOperations();
    final batch = _FakeDesktopBatchOperations(operations)
      ..fundingMetadataSaved = false;
    await pumpPaymentLinksScreen(
      tester,
      operations: operations,
      batchOperations: batch,
    );
    await _reviewTwoCards(tester);
    await tester.tap(find.text('Create 2 cards'));
    await tester.pumpAndSettle();
    expect(find.text('Try saving again'), findsOneWidget);

    await tester.tap(find.text('Try saving again'));
    await tester.pumpAndSettle();
    expect(batch.metadataRetries, 1);
    expect(find.byType(PaymentLinkBatchDetailDesktopView), findsOneWidget);

    await tester.tap(find.byType(AppBackLink).last);
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('payment_link_batch_batch-test')),
      findsOneWidget,
    );
    expect(batch.fundCalls, 1);
  });

  testWidgets('an upgrade hold leaves the group unsent and quotes again', (
    tester,
  ) async {
    final operations = FakePaymentLinkOperations();
    final batch = _FakeDesktopBatchOperations(operations)
      ..fundError = const PaymentLinkBatchPreSubmissionFailure(
        NetworkUpgradeHold.hold,
      );
    await pumpPaymentLinksScreen(
      tester,
      operations: operations,
      batchOperations: batch,
    );
    await _reviewTwoCards(tester);
    await tester.tap(find.text('Create 2 cards'));
    await tester.pumpAndSettle();

    expect(batch.fundCalls, 1);
    expect(find.text(networkUpgradeHoldText(testL10n)), findsOneWidget);
    expect(find.textContaining('couldn’t confirm the payment'), findsNothing);
    expect(
      find.text('No cards were funded. Review the amount and try again.'),
      findsNothing,
    );
    // Not locked: the group is quoted again and can be created.
    expect(batch.preparedCounts, [2, 2, 2]);
    batch.fundError = null;
    await tester.tap(find.text('Create 2 cards'));
    await tester.pumpAndSettle();
    expect(batch.fundCalls, 2);
  });

  testWidgets('funding does not report the group cost as missing ZEC', (
    tester,
  ) async {
    SyncState synced(int spendable) => SyncState(
      accountUuid: 'account-1',
      hasAccountScopedData: true,
      isSyncComplete: true,
      percentage: 1,
      displayTargetPercentage: 1,
      spendableBalance: BigInt.from(spendable),
      displaySpendableBalance: BigInt.from(spendable),
    );
    final syncNotifier = FakeSyncNotifier(synced(14223000000));
    final operations = FakePaymentLinkOperations();
    final batch = _FakeDesktopBatchOperations(operations)
      ..fundingMetadataSaved = false
      ..fundGate = Completer<void>();
    await pumpPaymentLinksScreen(
      tester,
      operations: operations,
      batchOperations: batch,
      syncNotifier: syncNotifier,
    );
    await _reviewTwoCards(tester);
    await tester.tap(find.text('Create 2 cards'));
    await tester.pump();

    // The funding spends the wallet's notes and its change is still pending.
    syncNotifier.emit(synced(0));
    await tester.pump();
    expect(find.text('Creating…'), findsOneWidget);
    expect(find.text('Additional ZEC needed'), findsNothing);

    batch.fundGate!.complete();
    await tester.pumpAndSettle();
    expect(find.text('Try saving again'), findsOneWidget);
    expect(find.text('Additional ZEC needed'), findsNothing);
  });

  testWidgets(
    'group creation masks the balance and shortfall in privacy mode',
    (tester) async {
      final semantics = tester.ensureSemantics();
      try {
        final operations = FakePaymentLinkOperations();
        await pumpPaymentLinksScreen(
          tester,
          operations: operations,
          batchOperations: _FakeDesktopBatchOperations(operations),
          privacyNotifier: _EnabledPrivacy(),
          syncNotifier: FakeSyncNotifier(
            SyncState(
              accountUuid: 'account-1',
              hasAccountScopedData: true,
              isSyncComplete: true,
              percentage: 1,
              displayTargetPercentage: 1,
              // Above 2 × 0.1 so the cards are quoted, below the 0.2005 total.
              spendableBalance: BigInt.from(20010000),
              displaySpendableBalance: BigInt.from(20010000),
            ),
          ),
        );
        await tester.tap(
          find.byKey(const ValueKey('payment_link_create_batch_button')),
        );
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byKey(const ValueKey('payment_link_bulk_amount')),
          '0.1',
        );
        await tester.pump(const Duration(milliseconds: 500));
        await tester.pumpAndSettle();

        expect(
          find.descendant(
            of: find.byKey(const ValueKey('payment_link_bulk_available')),
            matching: find.text('•••••• ZEC'),
          ),
          findsOneWidget,
        );
        expect(find.bySemanticsLabel('•••••• ZEC available'), findsOneWidget);
        final shortfall = find.ancestor(
          of: find.text('Additional ZEC needed'),
          matching: find.byType(Row),
        );
        expect(
          find.descendant(
            of: shortfall.first,
            matching: find.text('•••••• ZEC'),
          ),
          findsOneWidget,
        );
        // The draft's own cost stays visible; only balance-derived values hide.
        expect(find.text('0.2002 ZEC'), findsOneWidget);
        expect(find.text('0.2005 ZEC'), findsOneWidget);
        expect(find.textContaining('0.2001'), findsNothing);
        expect(find.textContaining('0.0004'), findsNothing);
        expect(find.textContaining('ZEC ZEC'), findsNothing);
        expect(find.bySemanticsLabel(RegExp(r'0\.2001|0\.0004')), findsNothing);
      } finally {
        semantics.dispose();
      }
    },
  );

  for (final inFlight in [false, true]) {
    testWidgets('leaving the route discards an unsent group '
        '(${inFlight ? 'quote in flight' : 'quote ready'})', (tester) async {
      final operations = FakePaymentLinkOperations();
      final batch = _FakeDesktopBatchOperations(operations)
        ..prepareGate = inFlight ? Completer<void>() : null;
      await pumpPaymentLinksScreen(
        tester,
        operations: operations,
        batchOperations: batch,
      );
      await tester.tap(
        find.byKey(const ValueKey('payment_link_create_batch_button')),
      );
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('payment_link_bulk_amount')),
        '0.1',
      );
      await tester.pump(const Duration(milliseconds: 500));
      expect(batch.preparedCounts, [2]);

      // A sidebar route change disposes the screen; the group's card secrets
      // must not stay in secure storage.
      await tester.pumpWidget(const SizedBox());
      batch.prepareGate?.complete();
      await tester.pump();
      expect(batch.abandoned, ['batch-test']);
    });
  }

  testWidgets('an account switch mid-funding keeps the group save retry', (
    tester,
  ) async {
    final accountNotifier = SwitchablePaymentLinkAccountNotifier();
    final operations = FakePaymentLinkOperations();
    final batch = _FakeDesktopBatchOperations(operations)
      ..fundingMetadataSaved = false
      ..fundGate = Completer<void>();
    await pumpPaymentLinksScreen(
      tester,
      operations: operations,
      batchOperations: batch,
      accountNotifier: accountNotifier,
      bootstrap: twoAccountBootstrap,
    );
    await _reviewTwoCards(tester);
    await tester.tap(find.text('Create 2 cards'));
    await tester.pump();
    accountNotifier.setActiveAccount('account-2');
    await tester.pump();
    batch.fundGate!.complete();
    await tester.pumpAndSettle();

    expect(find.text('Try saving again'), findsOneWidget);
    await tester.tap(find.text('Try saving again'));
    await tester.pumpAndSettle();

    expect(batch.metadataRetries, 1);
    expect(
      find.text(
        'Cards were created under the previous account. '
        'Switch back to view them.',
      ),
      findsOneWidget,
    );
  });
}

class _InterruptedPreviewOperations extends FakePaymentLinkOperations {
  _InterruptedPreviewOperations(Completer<void> gate)
    : super(prepareClaimGates: {1: gate});

  @override
  Future<PaymentLinkClaimSession> prepareClaim(
    VizorPaymentLink link, {
    bool allowLongSync = false,
  }) async {
    final session = await super.prepareClaim(
      link,
      allowLongSync: allowLongSync,
    );
    if (allowLongSyncCalls.length == 1) {
      throw GiftCardPreparationInterrupted(
        GiftCardPreparationPauseReason.lifecycle,
      );
    }
    return session;
  }
}

class _EnabledPrivacy extends PrivacyModeNotifier {
  @override
  bool build() => true;
}

Future<void> _reviewTwoCards(WidgetTester tester) async {
  await tester.tap(
    find.byKey(const ValueKey('payment_link_create_batch_button')),
  );
  await tester.pumpAndSettle();
  await tester.enterText(
    find.byKey(const ValueKey('payment_link_bulk_amount')),
    '0.1',
  );
  await tester.pump(const Duration(milliseconds: 500));
  await tester.pumpAndSettle();
  await tester.tap(find.text('Review 2 cards'));
  await tester.pumpAndSettle();
}

class _FakeDesktopBatchOperations implements PaymentLinkBatchOperations {
  _FakeDesktopBatchOperations(this.operations);

  final FakePaymentLinkOperations operations;
  final List<int> preparedCounts = [];
  final List<PaymentLinkPresentation> preparedPresentations = [];
  List<String>? lastArtworkIds;
  final List<String> abandoned = [];
  Completer<void>? prepareGate;
  int fundCalls = 0;
  int metadataRetries = 0;
  Completer<void>? fundGate;
  Object? fundError;
  bool fundingMetadataSaved = true;
  final links = batchTestLinks;

  @override
  Future<PaymentLinkBatchDraft> prepareBatch({
    required int count,
    required BigInt amountZatoshi,
    required String sourceAccountUuid,
    required PaymentLinkPresentation presentation,
    List<String>? artworkIds,
  }) async {
    preparedCounts.add(count);
    preparedPresentations.add(presentation);
    lastArtworkIds = artworkIds;
    await prepareGate?.future;
    return PaymentLinkBatchDraft(
      id: 'batch-test',
      links: links,
      quote: PaymentLinkBatchQuote(
        sourceAccountUuid: sourceAccountUuid,
        count: count,
        recipientAmountZatoshi: amountZatoshi,
        fundingFeeZatoshi: BigInt.from(30000),
      ),
    );
  }

  @override
  Future<void> abandonUnsubmittedBatch(String batchId) async =>
      abandoned.add(batchId);

  @override
  Future<PaymentLinkBatchFundingResult> fundBatch(
    PaymentLinkBatchDraft draft,
  ) async {
    fundCalls++;
    await fundGate?.future;
    if (fundError case final error?) throw error;
    operations.records.addAll([
      for (var index = 0; index < links.length; index++)
        PaymentLinkRecoveryRecord(
          link: links[index],
          sourceAccountUuid: 'account-1',
          state: fundingMetadataSaved
              ? PaymentLinkRecoveryState.funded
              : PaymentLinkRecoveryState.draft,
          updatedAt: DateTime.utc(2026, 8, 6),
          fundingTxids: 'funding-txid',
          claimFeeReserveZatoshi: BigInt.from(10000),
          batchId: draft.id,
          batchIndex: index + 1,
          batchCount: links.length,
        ),
    ]);
    return PaymentLinkBatchFundingResult(
      draft: draft,
      txids: 'funding-txid',
      broadcastAccepted: true,
      fundingMetadataSaved: fundingMetadataSaved,
    );
  }

  @override
  Future<void> retryBatchFundingMetadata({
    required String batchId,
    required String fundingTxids,
  }) async {
    metadataRetries++;
    for (final (index, record) in operations.records.indexed) {
      if (record.batchId != batchId) continue;
      operations.records[index] = record.copyWith(
        state: PaymentLinkRecoveryState.funded,
        updatedAt: record.updatedAt,
      );
    }
  }
}

class _PendingCardPrice implements ZecMarketDataSource {
  final result = Completer<ZecMarketData?>();
  int fetchCount = 0;

  @override
  Future<ZecMarketData?> fetchMarketData() {
    fetchCount++;
    return result.future;
  }
}

class _RefreshingCardPrice implements ZecMarketDataSource {
  final requests = <Completer<ZecMarketData?>>[];

  @override
  Future<ZecMarketData?> fetchMarketData() {
    final request = Completer<ZecMarketData?>();
    requests.add(request);
    return request.future;
  }
}

Future<void> _reviewSingleCardForFeeTransition(WidgetTester tester) async {
  await tester.tap(find.text('Create new card'));
  await tester.pumpAndSettle();
  await tester.enterText(
    find.byKey(const ValueKey('payment_link_amount_editor')),
    '1',
  );
  await tester.pump(const Duration(milliseconds: 500));
  await tester.pumpAndSettle();
  await tester.tap(
    find.byKey(const ValueKey('payment_link_amount_continue_button')),
  );
  await tester.pumpAndSettle();
  await tester.tap(find.text('Start typing…'));
  await tester.pumpAndSettle();
  await tester.enterText(
    find.byKey(const ValueKey('payment_link_message_editor')),
    'Keep this message',
  );
  await tester.pump();
  await tester.tap(find.text('Review & confirm'));
  await tester.pumpAndSettle();
}

class _FeeTransitionCardOperations extends FakePaymentLinkOperations {
  final firstFunding = Completer<void>();
  bool nu7 = false;
  int attempts = 0;
  PaymentLinkFundingQuote? acceptedQuote;

  @override
  Future<PaymentLinkFundingQuote> quoteFunding({
    required BigInt amountZatoshi,
    required String sourceAccountUuid,
  }) async {
    await super.quoteFunding(
      amountZatoshi: amountZatoshi,
      sourceAccountUuid: sourceAccountUuid,
    );
    final fee = BigInt.from(nu7 ? 2000 : 10000);
    return PaymentLinkFundingQuote(
      sourceAccountUuid: sourceAccountUuid,
      recipientAmountZatoshi: amountZatoshi,
      fundingFeeZatoshi: fee,
      claimFeeReserveZatoshi: fee,
    );
  }

  @override
  Future<PaymentLinkFundingResult> createFundedLink({
    required BigInt amountZatoshi,
    required String sourceAccountUuid,
    PaymentLinkPresentation? presentation,
    PaymentLinkFundingQuote? expectedQuote,
  }) async {
    attempts++;
    if (attempts == 1) await firstFunding.future;
    if (expectedQuote!.claimFeeReserveZatoshi !=
        BigInt.from(nu7 ? 2000 : 10000)) {
      throw const PaymentLinkBatchQuoteChanged();
    }
    acceptedQuote = expectedQuote;
    return super.createFundedLink(
      amountZatoshi: amountZatoshi,
      sourceAccountUuid: sourceAccountUuid,
      presentation: presentation,
      expectedQuote: expectedQuote,
    );
  }
}
