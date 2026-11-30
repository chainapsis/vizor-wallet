import 'package:flutter/material.dart' show MaterialApp;
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zcash_wallet/src/core/theme/app_theme.dart';
import 'package:zcash_wallet/src/core/widgets/app_icon.dart';
import 'package:zcash_wallet/src/features/activity/activity_amount_text.dart';
import 'package:zcash_wallet/src/features/activity/activity_row_mapper.dart';
import 'package:zcash_wallet/src/features/activity/models/activity_row_data.dart';
import 'package:zcash_wallet/src/features/activity/swap_activity_row_mapper.dart';
import 'package:zcash_wallet/src/features/swap/models/swap_deposit_broadcast_result.dart';
import 'package:zcash_wallet/src/features/swap/models/swap_intent_presentation_mapper.dart';
import 'package:zcash_wallet/src/features/swap/models/swap_models.dart';
import 'package:zcash_wallet/src/rust/api/sync.dart' as rust_sync;
import 'package:zcash_wallet/src/core/l10n/app_language.dart';
import '../../support/test_l10n.dart';

void main() {
  testWidgets('maps swap records to shared activity feed rows', (tester) async {
    ActivityRowData? row;

    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: appLocalizationsDelegates,
        home: AppTheme(
          data: AppThemeData.light,
          child: Builder(
            builder: (context) {
              row = buildSwapActivityRow(
                context: context,
                item: SwapActivityRowItem(
                  intentId: 'swap-1',
                  providerLabel: 'NEAR Intents',
                  sellAmountText: '0.0030 ZEC',
                  receiveEstimateText: '0.21 USDC',
                  status: SwapIntentStatus.processing,
                  direction: SwapDirection.zecToExternal,
                  externalAsset: SwapAsset.usdc,
                  activityTimestamp: DateTime.now().subtract(
                    const Duration(minutes: 2),
                  ),
                  lastStatusCheckedAt: DateTime.now().subtract(
                    const Duration(minutes: 1),
                  ),
                ),
              );
              return const SizedBox.shrink();
            },
          ),
        ),
      ),
    );

    expect(row!.title, 'Swapping...');
    expect(row!.stableId, 'swap:swap-1');
    expect(row!.subtitle, 'ZEC Zcash');
    expect(row!.subtitleIconName, isNull);
    expect(row!.amountText, '-0.0030 ZEC');
    expect(row!.statusText, '3/4 In progress');
    expect(row!.statusIconName, AppIcons.loader);
    expect(row!.leadingProgressValue, 0.75);
    final progressMatch = RegExp(
      r'^(\d+)/(\d+) In progress$',
    ).firstMatch(row!.statusText);
    expect(progressMatch, isNotNull);
    expect(
      row!.leadingProgressValue,
      int.parse(progressMatch!.group(1)!) / int.parse(progressMatch.group(2)!),
    );
    expect(row!.timestampText, isNot('--'));
    // Results-only sub rows: in-flight swaps carry their state on the parent
    // progress ring, not a child row.
    expect(row!.childRows, isEmpty);
  });

  testWidgets('maps receive-ZEC swaps as inbound activity rows', (
    tester,
  ) async {
    ActivityRowData? row;

    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: appLocalizationsDelegates,
        home: AppTheme(
          data: AppThemeData.light,
          child: Builder(
            builder: (context) {
              row = buildSwapActivityRow(
                context: context,
                item: SwapActivityRowItem(
                  intentId: 'swap-2',
                  providerLabel: 'NEAR Intents',
                  sellAmountText: '0.21 USDC',
                  receiveEstimateText: '0.0030 ZEC',
                  status: SwapIntentStatus.awaitingExternalDeposit,
                  direction: SwapDirection.externalToZec,
                  externalAsset: SwapAsset.usdc,
                  activityTimestamp: DateTime.utc(2026, 5, 7, 10, 30),
                ),
              );
              return const SizedBox.shrink();
            },
          ),
        ),
      ),
    );

    expect(row!.title, 'Swapping...');
    expect(row!.subtitle, 'USDC on Ethereum');
    expect(row!.amountText, '-0.21 USDC');
    expect(row!.statusText, '1/4 In progress');
    expect(row!.statusIconName, AppIcons.loader);
    expect(row!.leadingProgressValue, 0.25);
    expect(row!.timestampText, isNot('--'));
    expect(row!.childRows, isEmpty);
  });

  testWidgets('a claimed external deposit stays on the first step', (
    tester,
  ) async {
    ActivityRowData? row;

    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: appLocalizationsDelegates,
        home: AppTheme(
          data: AppThemeData.light,
          child: Builder(
            builder: (context) {
              row = buildSwapActivityRow(
                context: context,
                item: SwapActivityRowItem(
                  intentId: 'swap-claimed',
                  providerLabel: 'NEAR Intents',
                  sellAmountText: '0.21 USDC',
                  receiveEstimateText: '0.0030 ZEC',
                  status: SwapIntentStatus.awaitingExternalDeposit,
                  direction: SwapDirection.externalToZec,
                  externalAsset: SwapAsset.usdc,
                  activityTimestamp: DateTime.utc(2026, 5, 7, 10, 30),
                  depositClaimedAt: DateTime.utc(2026, 5, 7, 10, 40),
                ),
              );
              return const SizedBox.shrink();
            },
          ),
        ),
      ),
    );

    // The user's tap is not a deposit until the provider sees one.
    expect(row!.statusText, '1/4 In progress');
    expect(row!.leadingProgressValue, 0.25);
  });

  testWidgets('maps pay records as payment activity rows', (tester) async {
    ActivityRowData? row;

    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: appLocalizationsDelegates,
        home: AppTheme(
          data: AppThemeData.light,
          child: Builder(
            builder: (context) {
              row = buildSwapActivityRow(
                context: context,
                item: const SwapActivityRowItem(
                  intentId: 'pay-usdc',
                  providerLabel: 'NEAR Intents',
                  sellAmountText: '4.0000 ZEC',
                  receiveEstimateText: '100.00 USDC',
                  status: SwapIntentStatus.complete,
                  direction: SwapDirection.zecToExternal,
                  externalAsset: SwapAsset.usdc,
                  payMode: true,
                  activityTimestamp: null,
                ),
              );
              return const SizedBox.shrink();
            },
          ),
        ),
      ),
    );

    expect(row!.title, 'Paid');
    expect(row!.subtitle, 'from shielded ZEC · Ethereum');
    expect(row!.leadingIconName, AppIcons.coins);
    expect(row!.amountText, '100.00 USDC');
    expect(row!.statusText, 'Completed');
    expect(row!.leadingProgressValue, isNull);
    expect(row!.childRows, isEmpty);
  });

  testWidgets('unsuccessful Pay rows show a debit only after deposit', (
    tester,
  ) async {
    late List<ActivityRowData> rows;

    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: appLocalizationsDelegates,
        home: AppTheme(
          data: AppThemeData.light,
          child: Builder(
            builder: (context) {
              SwapActivityRowItem item(
                SwapIntentStatus status, {
                bool hasDepositTxid = true,
                bool hasConfirmedDepositEvidence = true,
                String? depositedAmountText,
                String? refundedAmountText,
              }) {
                return SwapActivityRowItem(
                  intentId: 'pay-${status.name}-$hasDepositTxid',
                  providerLabel: 'NEAR Intents',
                  sellAmountText: '4.0000 ZEC',
                  receiveEstimateText: '100.00 USDC',
                  status: status,
                  direction: SwapDirection.zecToExternal,
                  externalAsset: SwapAsset.usdc,
                  depositWalletTxidHex: hasDepositTxid
                      ? 'wallet-order-deposit'
                      : null,
                  hasConfirmedDepositEvidence: hasConfirmedDepositEvidence,
                  depositedAmountText: depositedAmountText,
                  refundedAmountText: refundedAmountText,
                  payMode: true,
                  activityTimestamp: null,
                );
              }

              rows = [
                buildSwapActivityRow(
                  context: context,
                  item: item(SwapIntentStatus.failed),
                ),
                buildSwapActivityRow(
                  context: context,
                  item: item(
                    SwapIntentStatus.incompleteDeposit,
                    depositedAmountText: '1.2500 ZEC',
                  ),
                ),
                buildSwapActivityRow(
                  context: context,
                  item: item(
                    SwapIntentStatus.failed,
                    hasDepositTxid: false,
                    hasConfirmedDepositEvidence: false,
                    depositedAmountText: '0 ZEC',
                  ),
                ),
                buildSwapActivityRow(
                  context: context,
                  item: item(
                    SwapIntentStatus.failed,
                    hasDepositTxid: false,
                    depositedAmountText: '0.7500 ZEC',
                  ),
                ),
                buildSwapActivityRow(
                  context: context,
                  item: item(
                    SwapIntentStatus.failed,
                    hasConfirmedDepositEvidence: false,
                  ),
                ),
                buildSwapActivityRow(
                  context: context,
                  item: item(
                    SwapIntentStatus.failed,
                    depositedAmountText: '0 ZEC',
                  ),
                ),
                buildSwapActivityRow(
                  context: context,
                  item: item(SwapIntentStatus.refunded),
                ),
                buildSwapActivityRow(
                  context: context,
                  item: item(
                    SwapIntentStatus.refunded,
                    refundedAmountText: '0.0100 ZEC',
                  ),
                ),
              ];
              return const SizedBox.shrink();
            },
          ),
        ),
      ),
    );

    expect(rows.map((row) => row.amountText), [
      '-4.0000 ZEC',
      '-1.2500 ZEC',
      '100.00 USDC',
      '0.7500 ZEC',
      '100.00 USDC',
      '-4.0000 ZEC',
      '4.0000 ZEC',
      '0.0100 ZEC',
    ]);
  });

  testWidgets('mobile swap activity rows compact large amounts', (
    tester,
  ) async {
    ActivityRowData? row;

    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: appLocalizationsDelegates,
        home: AppTheme(
          data: AppThemeData.light,
          child: Builder(
            builder: (context) {
              row = buildSwapActivityRow(
                context: context,
                item: const SwapActivityRowItem(
                  intentId: 'swap-mobile-amounts',
                  providerLabel: 'NEAR Intents',
                  sellAmountText: '999,999.99 USDC',
                  receiveEstimateText: '1234567.891234 USDC',
                  status: SwapIntentStatus.complete,
                  direction: SwapDirection.zecToExternal,
                  externalAsset: SwapAsset.usdc,
                  activityTimestamp: null,
                ),
              );
              return const SizedBox.shrink();
            },
          ),
        ),
      ),
    );

    // Mobile rows drop the outgoing minus.
    expect(row!.amountText, '999.999K USDC');
    expect(row!.childRows, hasLength(1));
    expect(row!.childRows.single.amountText, '+1.234M USDC');
  }, tags: 'mobile');

  testWidgets('maps broadcast deposits to the confirmation step', (
    tester,
  ) async {
    ActivityRowData? row;

    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: appLocalizationsDelegates,
        home: AppTheme(
          data: AppThemeData.light,
          child: Builder(
            builder: (context) {
              row = buildSwapActivityRow(
                context: context,
                item: const SwapActivityRowItem(
                  intentId: 'swap-confirming-deposit',
                  providerLabel: 'NEAR Intents',
                  sellAmountText: '0.0030 ZEC',
                  receiveEstimateText: '0.21 USDC',
                  status: SwapIntentStatus.awaitingDeposit,
                  direction: SwapDirection.zecToExternal,
                  externalAsset: SwapAsset.usdc,
                  depositTxHash: 'zec-deposit-txid',
                  activityTimestamp: null,
                ),
              );
              return const SizedBox.shrink();
            },
          ),
        ),
      ),
    );

    expect(row!.statusText, '2/4 In progress');
    expect(row!.statusIconName, AppIcons.loader);
    expect(row!.leadingProgressValue, 0.5);
    expect(row!.childRows, isEmpty);
  });

  testWidgets('masks swap row amounts in privacy mode', (tester) async {
    ActivityRowData? row;

    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: appLocalizationsDelegates,
        home: AppTheme(
          data: AppThemeData.light,
          child: Builder(
            builder: (context) {
              row = buildSwapActivityRow(
                context: context,
                privacyModeEnabled: true,
                item: const SwapActivityRowItem(
                  intentId: 'swap-private',
                  providerLabel: 'NEAR Intents',
                  sellAmountText: '0.0030 ZEC',
                  receiveEstimateText: '0.21 USDC',
                  status: SwapIntentStatus.complete,
                  direction: SwapDirection.zecToExternal,
                  externalAsset: SwapAsset.usdc,
                  activityTimestamp: null,
                ),
              );
              return const SizedBox.shrink();
            },
          ),
        ),
      ),
    );

    // Each leg keeps its own symbol: the USDC deposit is not labelled ZEC.
    expect(row!.amountText, '••• ZEC');
    expect(row!.statusText, 'Completed');
    expect(row!.leadingProgressValue, isNull);
    expect(row!.childRows, hasLength(1));
    expect(row!.childRows.single.stableId, 'swap:swap-private:deposited');
    expect(row!.childRows.single.amountText, '••• USDC');
  });

  testWidgets('swap rows cut provider ZEC amounts to four decimals', (
    tester,
  ) async {
    final rows = <ActivityRowData>[];
    SwapActivityRowItem item(String id, String deposited, {bool pay = false}) =>
        SwapActivityRowItem(
          intentId: id,
          providerLabel: 'NEAR Intents',
          sellAmountText: '1.0000 ZEC',
          receiveEstimateText: '700 USDT',
          status: SwapIntentStatus.refunded,
          direction: SwapDirection.zecToExternal,
          externalAsset: SwapAsset.usdt,
          activityTimestamp: null,
          refundedAmountText: deposited,
          payMode: pay,
        );

    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: appLocalizationsDelegates,
        home: AppTheme(
          data: AppThemeData.light,
          child: Builder(
            builder: (context) {
              rows
                ..clear()
                ..addAll([
                  for (final entry in [
                    item('long', '725.18640253 ZEC'),
                    item('small', '0.00312345 ZEC'),
                    item('pay', '725.18640253 ZEC', pay: true),
                  ])
                    buildSwapActivityRow(context: context, item: entry),
                ]);
              return const SizedBox.shrink();
            },
          ),
        ),
      ),
    );

    expect(rows.map((row) => row.amountText), [
      activityAmountTextForFormFactor('725.1864 ZEC'),
      // Under 0.01 ZEC every digit stays, as on transaction rows.
      activityAmountTextForFormFactor('0.00312345 ZEC'),
      activityAmountTextForFormFactor('725.1864 ZEC'),
    ]);
  });

  group('unused ZEC under its swap', () {
    SwapActivityRowItem unusedItem({
      SwapIntentStatus status = SwapIntentStatus.complete,
      bool payMode = false,
    }) => SwapActivityRowItem(
      intentId: 'swap-unused',
      providerLabel: 'NEAR Intents',
      sellAmountText: '1.00 ZEC',
      receiveEstimateText: '700 USDT',
      status: status,
      direction: SwapDirection.zecToExternal,
      externalAsset: SwapAsset.usdt,
      activityTimestamp: null,
      depositedAmountText: '1.02 ZEC',
      refundedAmountText: '0.0199 ZEC',
      payMode: payMode,
    );

    Future<ActivityRowData> rowFor(
      WidgetTester tester,
      SwapActivityRowItem item, {
      String? returnedAmountText = '+0.0199 ZEC',
      VoidCallback? onReturnedLegTap,
      bool privacyModeEnabled = false,
    }) async {
      ActivityRowData? row;
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: appLocalizationsDelegates,
          home: AppTheme(
            data: AppThemeData.light,
            child: Builder(
              builder: (context) {
                row = buildSwapActivityRow(
                  context: context,
                  item: item,
                  privacyModeEnabled: privacyModeEnabled,
                  returnedAmountText: returnedAmountText,
                  onReturnedLegTap: onReturnedLegTap,
                );
                return const SizedBox.shrink();
              },
            ),
          ),
        ),
      );
      return row!;
    }

    testWidgets('a swap lists its unused ZEC after what it delivered', (
      tester,
    ) async {
      var taps = 0;
      final row = await rowFor(
        tester,
        unusedItem(),
        onReturnedLegTap: () => taps++,
      );

      // The parent shows what left the wallet, so the rows add up to the
      // ZEC the swap used.
      expect(row.amountText, activityAmountTextForFormFactor('-1.02 ZEC'));
      expect(row.childRows.map((child) => child.stableId), [
        'swap:swap-unused:deposited',
        'swap:swap-unused:returned',
      ]);
      final returned = row.childRows.last;
      expect(returned.title, 'Unused ZEC');
      expect(
        returned.amountText,
        activityAmountTextForFormFactor('+0.0199 ZEC'),
      );
      returned.onTap!();
      expect(taps, 1);
    });

    testWidgets('a payment shows its unused ZEC as its only sub row', (
      tester,
    ) async {
      final row = await rowFor(tester, unusedItem(payMode: true));

      // A payment row keeps the amount it paid.
      expect(row.amountText, activityAmountTextForFormFactor('700 USDT'));
      expect(row.childRows.map((child) => child.stableId), [
        'swap:swap-unused:returned',
      ]);
    });

    testWidgets('the unused ZEC is masked in privacy mode', (tester) async {
      final row = await rowFor(tester, unusedItem(), privacyModeEnabled: true);

      expect(row.childRows.last.amountText, '••• ZEC');
    });

    testWidgets('a swap whose refund the wallet lacks keeps its sell amount', (
      tester,
    ) async {
      final row = await rowFor(tester, unusedItem(), returnedAmountText: null);

      expect(row.amountText, activityAmountTextForFormFactor('-1.00 ZEC'));
      expect(row.childRows.map((child) => child.stableId), [
        'swap:swap-unused:deposited',
      ]);
    });

    testWidgets('a swap that did not complete shows no unused ZEC', (
      tester,
    ) async {
      final row = await rowFor(
        tester,
        unusedItem(status: SwapIntentStatus.refunded),
      );

      expect(
        row.childRows.map((child) => child.stableId),
        isNot(contains('swap:swap-unused:returned')),
      );
    });
  });

  testWidgets('masks external and Pay rows with their own symbol', (
    tester,
  ) async {
    final rows = <ActivityRowData>[];

    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: appLocalizationsDelegates,
        home: AppTheme(
          data: AppThemeData.light,
          child: Builder(
            builder: (context) {
              rows
                ..clear()
                ..addAll([
                  buildSwapActivityRow(
                    context: context,
                    privacyModeEnabled: true,
                    item: const SwapActivityRowItem(
                      intentId: 'swap-usdc-private',
                      providerLabel: 'NEAR Intents',
                      sellAmountText: '101.23 USDC',
                      receiveEstimateText: '4.12 ZEC',
                      status: SwapIntentStatus.processing,
                      direction: SwapDirection.externalToZec,
                      externalAsset: SwapAsset.usdc,
                      activityTimestamp: null,
                    ),
                  ),
                  buildSwapActivityRow(
                    context: context,
                    privacyModeEnabled: true,
                    item: const SwapActivityRowItem(
                      intentId: 'pay-usdc-private',
                      providerLabel: 'NEAR Intents',
                      sellAmountText: '0.75 ZEC',
                      receiveEstimateText: '70.00 USDC',
                      status: SwapIntentStatus.complete,
                      direction: SwapDirection.zecToExternal,
                      externalAsset: SwapAsset.usdc,
                      activityTimestamp: null,
                      payMode: true,
                    ),
                  ),
                  buildSwapActivityRow(
                    context: context,
                    privacyModeEnabled: true,
                    item: const SwapActivityRowItem(
                      intentId: 'swap-empty-private',
                      providerLabel: 'NEAR Intents',
                      sellAmountText: '',
                      receiveEstimateText: '',
                      status: SwapIntentStatus.processing,
                      direction: SwapDirection.zecToExternal,
                      externalAsset: SwapAsset.usdc,
                      activityTimestamp: null,
                    ),
                  ),
                ]);
              return const SizedBox.shrink();
            },
          ),
        ),
      ),
    );

    expect(rows[0].amountText, '••• USDC');
    expect(rows[1].amountText, '••• USDC');
    // No recorded amount: the placeholder carries no value to hide.
    expect(rows[2].amountText, '--');
    for (final row in rows) {
      expect(row.amountText, isNot(contains('ZEC ZEC')));
      expect(row.amountText, isNot(matches(RegExp(r'\d'))));
    }
  });

  testWidgets('maps failed swaps without refund semantics', (tester) async {
    ActivityRowData? row;

    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: appLocalizationsDelegates,
        home: AppTheme(
          data: AppThemeData.light,
          child: Builder(
            builder: (context) {
              row = buildSwapActivityRow(
                context: context,
                item: const SwapActivityRowItem(
                  intentId: 'swap-failed',
                  providerLabel: 'NEAR Intents',
                  sellAmountText: '101.23 USDC',
                  receiveEstimateText: '4.12 ZEC',
                  status: SwapIntentStatus.failed,
                  direction: SwapDirection.externalToZec,
                  externalAsset: SwapAsset.usdc,
                  activityTimestamp: null,
                ),
              );
              return const SizedBox.shrink();
            },
          ),
        ),
      ),
    );

    expect(row!.title, 'Swap failed');
    expect(row!.amountText, '-101.23 USDC');
    expect(row!.amountIconName, isNull);
    expect(row!.amountSubtitle, isNull);
    expect(row!.statusText, 'Failed');
    expect(row!.statusIconName, AppIcons.skull);
    expect(row!.leadingProgressValue, isNull);
    expect(row!.childRows, isEmpty);
  });

  testWidgets('maps expired swaps as failed without refunding the amount', (
    tester,
  ) async {
    ActivityRowData? row;

    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: appLocalizationsDelegates,
        home: AppTheme(
          data: AppThemeData.light,
          child: Builder(
            builder: (context) {
              row = buildSwapActivityRow(
                context: context,
                item: const SwapActivityRowItem(
                  intentId: 'swap-timeout',
                  providerLabel: 'NEAR Intents',
                  sellAmountText: '101.23 USDC',
                  receiveEstimateText: '4.12 ZEC',
                  status: SwapIntentStatus.expired,
                  direction: SwapDirection.externalToZec,
                  externalAsset: SwapAsset.usdc,
                  activityTimestamp: null,
                ),
              );
              return const SizedBox.shrink();
            },
          ),
        ),
      ),
    );

    expect(row!.title, 'Swap failed');
    expect(row!.amountText, '101.23 USDC');
    expect(row!.amountIconName, isNull);
    expect(row!.amountSubtitle, 'Timeout');
    expect(row!.amountSubtitleIconName, AppIcons.time);
    expect(row!.statusText, 'Failed');
    expect(row!.statusIconName, AppIcons.skull);
    expect(row!.leadingProgressValue, isNull);
    expect(row!.childRows, isEmpty);
  });

  test('maps persisted swap records to activity row items', () {
    final createdAt = DateTime.utc(2026, 5, 7, 10);
    final updatedAt = DateTime.utc(2026, 5, 7, 10, 30);
    final checkedAt = DateTime.utc(2026, 5, 7, 10, 31);
    final item = swapActivityRowItemsFromRecords([
      SwapIntentRecord(
        id: 'swap-record',
        providerLabel: 'NEAR Intents',
        pairText: 'ZEC -> USDC',
        sellAmountText: '0.0030 ZEC',
        receiveEstimateText: '0.21 USDC',
        status: SwapIntentStatus.processing,
        nextAction: 'Swap is processing',
        direction: SwapDirection.zecToExternal,
        externalAsset: SwapAsset.usdc,
        depositTxHash: 'zec-deposit-txid',
        providerRefundInfo: const SwapProviderRefundInfo(
          depositedAmountText: '0.0028 ZEC',
          refundedAmountText: '0.0025 ZEC',
        ),
        payMode: true,
        createdAt: createdAt,
        updatedAt: updatedAt,
        lastStatusCheckedAt: checkedAt,
      ),
    ]).single;

    expect(item.intentId, 'swap-record');
    expect(item.providerLabel, 'NEAR Intents');
    expect(item.sellAmountText, '0.0030 ZEC');
    expect(item.receiveEstimateText, '0.21 USDC');
    expect(item.status, SwapIntentStatus.processing);
    expect(item.direction, SwapDirection.zecToExternal);
    expect(item.externalAsset, SwapAsset.usdc);
    expect(item.depositTxHash, 'zec-deposit-txid');
    expect(item.depositedAmountText, '0.0028 ZEC');
    expect(item.refundedAmountText, '0.0025 ZEC');
    expect(item.payMode, isTrue);
    expect(item.activityTimestamp, createdAt);
    expect(item.lastStatusCheckedAt, checkedAt);
  });

  test(
    'uses provider origin txid when the local Pay checkpoint is missing',
    () {
      const originDisplayOrder =
          '0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef';
      final item = swapActivityRowItemsFromRecords([
        const SwapIntentRecord(
          id: 'provider-recovered-pay',
          providerLabel: 'NEAR Intents',
          pairText: 'ZEC -> USDC',
          sellAmountText: '1.5000 ZEC',
          receiveEstimateText: '105.25 USDC',
          status: SwapIntentStatus.failed,
          nextAction: 'Payment failed',
          direction: SwapDirection.zecToExternal,
          externalAsset: SwapAsset.usdc,
          originChainTxHash: originDisplayOrder,
          payMode: true,
        ),
      ]).single;

      expect(
        item.depositWalletTxidHex,
        swapChainTxidToWalletTxidHex(originDisplayOrder),
      );
      expect(item.hasConfirmedDepositEvidence, isTrue);
    },
  );

  test('does not confirm a locally-created pending broadcast', () {
    const depositDisplayOrder =
        '0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef';
    final item = SwapActivityRowItem.fromRecord(
      const SwapIntentRecord(
        id: 'pending-pay-broadcast',
        providerLabel: 'NEAR Intents',
        pairText: 'ZEC -> USDC',
        sellAmountText: '1.5000 ZEC',
        receiveEstimateText: '105.25 USDC',
        status: SwapIntentStatus.failed,
        nextAction: 'Payment failed',
        direction: SwapDirection.zecToExternal,
        externalAsset: SwapAsset.usdc,
        depositTxHash: depositDisplayOrder,
        broadcastStatus: SwapDepositBroadcastStatus.pendingBroadcast,
        payMode: true,
      ),
    );

    expect(item.depositWalletTxidHex, isNotNull);
    expect(item.hasConfirmedDepositEvidence, isFalse);
    expect(swapActivityRowAbsorbsDepositLeg(item), isFalse);
  });

  test('does not confirm a failed Pay from local broadcast evidence alone', () {
    const depositDisplayOrder =
        '0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef';
    final item = SwapActivityRowItem.fromRecord(
      const SwapIntentRecord(
        id: 'failed-local-broadcast',
        providerLabel: 'NEAR Intents',
        pairText: 'ZEC -> USDC',
        sellAmountText: '1.5000 ZEC',
        receiveEstimateText: '105.25 USDC',
        status: SwapIntentStatus.failed,
        nextAction: 'Payment failed',
        direction: SwapDirection.zecToExternal,
        externalAsset: SwapAsset.usdc,
        depositTxHash: depositDisplayOrder,
        broadcastStatus: SwapDepositBroadcastStatus.broadcasted,
        payMode: true,
      ),
    );

    expect(item.depositWalletTxidHex, isNotNull);
    expect(item.hasConfirmedDepositEvidence, isFalse);
    expect(swapActivityRowAbsorbsDepositLeg(item), isFalse);
  });

  test(
    'keeps amount-only provider recovery separate from the wallet debit',
    () {
      final item = SwapActivityRowItem.fromRecord(
        const SwapIntentRecord(
          id: 'amount-only-provider-recovery',
          providerLabel: 'NEAR Intents',
          pairText: 'ZEC -> USDC',
          sellAmountText: '1.5000 ZEC',
          receiveEstimateText: '105.25 USDC',
          status: SwapIntentStatus.failed,
          nextAction: 'Payment failed',
          direction: SwapDirection.zecToExternal,
          externalAsset: SwapAsset.usdc,
          providerRefundInfo: SwapProviderRefundInfo(
            depositedAmountText: '0.7500 ZEC',
          ),
          payMode: true,
        ),
      );

      expect(item.hasConfirmedDepositEvidence, isTrue);
      expect(item.depositWalletTxidHex, isNull);
      expect(swapActivityRowAbsorbsDepositLeg(item), isFalse);
    },
  );

  testWidgets('keeps completed swap row timestamp separate from receive leg', (
    tester,
  ) async {
    ActivityRowData? row;
    final createdAt = DateTime.now().subtract(const Duration(hours: 2));
    final completedAt = DateTime.now().subtract(const Duration(minutes: 1));

    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: appLocalizationsDelegates,
        home: AppTheme(
          data: AppThemeData.light,
          child: Builder(
            builder: (context) {
              row = buildSwapActivityRow(
                context: context,
                item: SwapActivityRowItem(
                  intentId: 'swap-complete',
                  providerLabel: 'NEAR Intents',
                  sellAmountText: '0.0030 ZEC',
                  receiveEstimateText: '0.21 USDC',
                  status: SwapIntentStatus.complete,
                  direction: SwapDirection.zecToExternal,
                  externalAsset: SwapAsset.usdc,
                  activityTimestamp: createdAt,
                  completedAt: completedAt,
                ),
              );
              return const SizedBox.shrink();
            },
          ),
        ),
      ),
    );

    expect(row!.timestampText, formatActivityTimestamp(testL10n, createdAt));
    expect(row!.childRows, hasLength(1));
    expect(row!.childRows.single.title, 'Deposited USDC');
    expect(row!.childRows.single.amountText, '+0.21 USDC');
    expect(row!.childRows.single.leadingIconName, AppIcons.swapArrows);
    // The result sub row carries no secondary status/timestamp line.
    expect(row!.childRows.single.timestampText, isEmpty);
    expect(row!.childRows.single.statusText, isEmpty);
    expect(row!.childRows.single.onTap, isNull);
  });

  testWidgets('marks only confidential swap and pay rows', (tester) async {
    SwapActivityRowItem item({
      required bool confidential,
      bool payMode = false,
    }) {
      return SwapActivityRowItem.fromRecord(
        SwapIntentRecord(
          id: 'swap-${confidential ? 'confidential' : 'standard'}-$payMode',
          providerLabel: 'NEAR Intents',
          pairText: 'ZEC -> USDC',
          sellAmountText: '0.0030 ZEC',
          receiveEstimateText: '0.21 USDC',
          status: SwapIntentStatus.processing,
          nextAction: 'Wait for the swap',
          direction: SwapDirection.zecToExternal,
          externalAsset: SwapAsset.usdc,
          payMode: payMode,
          confidential: confidential,
        ),
      );
    }

    final rows = <String, ActivityRowData>{};
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: appLocalizationsDelegates,
        home: AppTheme(
          data: AppThemeData.light,
          child: Builder(
            builder: (context) {
              for (final (name, entry) in [
                ('swap', item(confidential: true)),
                ('pay', item(confidential: true, payMode: true)),
                ('standard', item(confidential: false)),
              ]) {
                rows[name] = buildSwapActivityRow(
                  context: context,
                  item: entry,
                );
              }
              return const SizedBox.shrink();
            },
          ),
        ),
      ),
    );

    expect(rows['swap']!.subtitleIconName, AppIcons.incognito);
    expect(rows['pay']!.subtitleIconName, AppIcons.incognito);
    expect(rows['pay']!.leadingIconName, AppIcons.coins);
    expect(rows['standard']!.subtitleIconName, isNull);
    // The label travels with the row, so every screen that draws the mark
    // names it for screen readers.
    expect(rows['swap']!.subtitleIconSemanticLabel, 'Confidential');
    expect(rows['pay']!.subtitleIconSemanticLabel, 'Confidential');
    expect(rows['standard']!.subtitleIconSemanticLabel, isNull);
  });

  testWidgets(
    'completed external->ZEC swap absorbs the settled receive amount and tap',
    (tester) async {
      ActivityRowData? row;
      var legTaps = 0;

      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: appLocalizationsDelegates,
          home: AppTheme(
            data: AppThemeData.light,
            child: Builder(
              builder: (context) {
                row = buildSwapActivityRow(
                  context: context,
                  receivedAmountText: '+12.13 ZEC',
                  onReceivedLegTap: () => legTaps += 1,
                  item: const SwapActivityRowItem(
                    intentId: 'swap-receive',
                    providerLabel: 'NEAR Intents',
                    sellAmountText: '101.23 USDC',
                    receiveEstimateText: '4.12 ZEC',
                    status: SwapIntentStatus.complete,
                    direction: SwapDirection.externalToZec,
                    externalAsset: SwapAsset.usdc,
                    activityTimestamp: null,
                  ),
                );
                return const SizedBox.shrink();
              },
            ),
          ),
        ),
      );

      expect(row!.title, 'Swapped');
      expect(row!.childRows, hasLength(1));
      final child = row!.childRows.single;
      expect(child.stableId, 'swap:swap-receive:received');
      expect(child.title, 'Received ZEC');
      // The absorbed on-chain receive carries the real settled amount, which
      // wins over the quote estimate ('+4.12 ZEC').
      expect(child.amountText, '+12.13 ZEC');
      expect(child.leadingIconName, AppIcons.swapArrows);
      expect(child.timestampText, isEmpty);
      expect(child.statusText, isEmpty);
      expect(child.onTap, isNotNull);

      child.onTap!();
      expect(legTaps, 1);
    },
  );

  testWidgets(
    'completed external->ZEC swap falls back to the receive estimate',
    (tester) async {
      ActivityRowData? row;

      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: appLocalizationsDelegates,
          home: AppTheme(
            data: AppThemeData.light,
            child: Builder(
              builder: (context) {
                row = buildSwapActivityRow(
                  context: context,
                  // No absorbed payout yet, and no tap handler available.
                  item: const SwapActivityRowItem(
                    intentId: 'swap-receive-pending-tx',
                    providerLabel: 'NEAR Intents',
                    sellAmountText: '101.23 USDC',
                    receiveEstimateText: '4.12 ZEC',
                    status: SwapIntentStatus.complete,
                    direction: SwapDirection.externalToZec,
                    externalAsset: SwapAsset.usdc,
                    activityTimestamp: null,
                  ),
                );
                return const SizedBox.shrink();
              },
            ),
          ),
        ),
      );

      expect(row!.childRows, hasLength(1));
      final child = row!.childRows.single;
      expect(child.title, 'Received ZEC');
      expect(child.amountText, '+4.12 ZEC');
      // Without a matched payout there is nothing to navigate to.
      expect(child.onTap, isNull);
    },
  );

  testWidgets(
    'privacy mode masks the receive leg even with an absorbed amount',
    (tester) async {
      ActivityRowData? row;
      var legTaps = 0;

      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: appLocalizationsDelegates,
          home: AppTheme(
            data: AppThemeData.light,
            child: Builder(
              builder: (context) {
                row = buildSwapActivityRow(
                  context: context,
                  privacyModeEnabled: true,
                  receivedAmountText: '+12.13 ZEC',
                  onReceivedLegTap: () => legTaps += 1,
                  item: const SwapActivityRowItem(
                    intentId: 'swap-receive-private',
                    providerLabel: 'NEAR Intents',
                    sellAmountText: '101.23 USDC',
                    receiveEstimateText: '4.12 ZEC',
                    status: SwapIntentStatus.complete,
                    direction: SwapDirection.externalToZec,
                    externalAsset: SwapAsset.usdc,
                    activityTimestamp: null,
                  ),
                );
                return const SizedBox.shrink();
              },
            ),
          ),
        ),
      );

      expect(row!.childRows, hasLength(1));
      final child = row!.childRows.single;
      expect(child.title, 'Received ZEC');
      expect(child.amountText, '••• ZEC');
      expect(row!.amountText, '••• USDC');
      // The leg stays tappable so the user can still open the masked receipt.
      expect(child.onTap, isNotNull);
      child.onTap!();
      expect(legTaps, 1);
    },
  );

  testWidgets('refunded external->ZEC swap shows the recorded refund', (
    tester,
  ) async {
    ActivityRowData? row;

    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: appLocalizationsDelegates,
        home: AppTheme(
          data: AppThemeData.light,
          child: Builder(
            builder: (context) {
              row = buildSwapActivityRow(
                context: context,
                item: const SwapActivityRowItem(
                  intentId: 'swap-refund-external',
                  providerLabel: 'NEAR Intents',
                  sellAmountText: '101.23 USDC',
                  receiveEstimateText: '4.12 ZEC',
                  refundedAmountText: '100.9 USDC',
                  status: SwapIntentStatus.refunded,
                  direction: SwapDirection.externalToZec,
                  externalAsset: SwapAsset.usdc,
                  activityTimestamp: null,
                ),
              );
              return const SizedBox.shrink();
            },
          ),
        ),
      ),
    );

    expect(row!.title, 'Swap refunded');
    expect(row!.subtitle, 'USDC on Ethereum');
    expect(row!.amountText, '100.9 USDC');
    // The status line carries the refund icon; the amount stays plain.
    expect(row!.amountIconName, isNull);
    expect(row!.statusText, 'Refunded');
    expect(row!.statusIconName, AppIcons.uturnUp);
    expect(row!.leadingProgressValue, isNull);
    expect(row!.childRows, isEmpty);
  });

  testWidgets('a status-only refund shows its amount as not reported', (
    tester,
  ) async {
    // A flexible incoming swap quoted 70 USDC. The user sent 35 and NEAR
    // refunded 34, but the token left NEAR's catalog before the last status,
    // so the status cannot state the refund.
    final quoted = swapIntentsFromRecords([
      const SwapIntentRecord(
        id: 'flex-refund',
        providerLabel: 'NEAR Intents',
        pairText: 'USDC -> ZEC',
        sellAmountText: '70 USDC',
        receiveEstimateText: '0.7 ZEC',
        status: SwapIntentStatus.processing,
        nextAction: 'Swap is processing',
        direction: SwapDirection.externalToZec,
        externalAsset: SwapAsset.usdc,
        depositAddress: '0xdeposit',
        privateAddress: true,
      ),
    ]).single;
    final refunded = updateSwapIntentFromSnapshot(
      quoted,
      const SwapIntentSnapshot(
        id: 'flex-refund',
        providerLabel: 'NEAR Intents',
        pairText: 'Unlisted token -> ZEC',
        sellAmountText: kSwapNotReportedToken,
        receiveEstimateText: kSwapNotReportedToken,
        status: SwapIntentStatus.refunded,
        nextAction: 'Refunded',
        depositInstruction: SwapDepositInstruction(
          asset: SwapAsset.usdc,
          address: '0xdeposit',
          expiresInLabel: 'expired',
          reuseWarning: 'Do not reuse',
        ),
        providerStatusRaw: 'REFUNDED',
        providerSwapType: 'FLEX_INPUT',
        refundedAmountBaseUnits: '34000000',
        statusOnly: true,
      ),
    );
    ActivityRowData? row;
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: appLocalizationsDelegates,
        home: AppTheme(
          data: AppThemeData.light,
          child: Builder(
            builder: (context) {
              row = buildSwapActivityRow(
                context: context,
                item: SwapActivityRowItem.fromRecord(
                  SwapIntentRecord.fromIntent(refunded),
                ),
              );
              return const SizedBox.shrink();
            },
          ),
        ),
      ),
    );

    expect(row!.title, 'Swap refunded');
    expect(
      row!.amountText,
      testL10n.swapActivityNotReported,
      reason: 'not the 70 quoted',
    );
  });

  testWidgets('refunded ZEC->external swap labels the ZEC refund', (
    tester,
  ) async {
    ActivityRowData? row;

    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: appLocalizationsDelegates,
        home: AppTheme(
          data: AppThemeData.light,
          child: Builder(
            builder: (context) {
              row = buildSwapActivityRow(
                context: context,
                item: const SwapActivityRowItem(
                  intentId: 'swap-refund-zec',
                  providerLabel: 'NEAR Intents',
                  sellAmountText: '0.9000 ZEC',
                  receiveEstimateText: '63.16 USDC',
                  status: SwapIntentStatus.refunded,
                  direction: SwapDirection.zecToExternal,
                  externalAsset: SwapAsset.usdc,
                  activityTimestamp: null,
                ),
              );
              return const SizedBox.shrink();
            },
          ),
        ),
      ),
    );

    expect(row!.title, 'Swap refunded');
    expect(row!.subtitle, 'ZEC Zcash');
    // Without a recorded refund amount the row keeps the deposit amount.
    expect(row!.amountText, '0.9000 ZEC');
    expect(row!.statusText, 'Refunded');
    expect(row!.childRows, isEmpty);
  });

  test('fromRecord byte-reverses the destination and deposit tx hashes', () {
    const destinationDisplayOrder =
        'aabbccddeeff00112233445566778899aabbccddeeff00112233445566778899';
    const destinationWalletOrder =
        '99887766554433221100ffeeddccbbaa99887766554433221100ffeeddccbbaa';
    const depositDisplayOrder =
        '0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef';
    final expectedDepositWalletOrder = swapChainTxidToWalletTxidHex(
      depositDisplayOrder,
    );

    final item = SwapActivityRowItem.fromRecord(
      SwapIntentRecord(
        id: 'swap-hashes',
        providerLabel: 'NEAR Intents',
        pairText: 'USDC -> ZEC',
        sellAmountText: '101.23 USDC',
        receiveEstimateText: '4.12 ZEC',
        status: SwapIntentStatus.complete,
        nextAction: 'Swap complete',
        direction: SwapDirection.externalToZec,
        externalAsset: SwapAsset.usdc,
        depositTxHash: depositDisplayOrder,
        destinationChainTxHash: destinationDisplayOrder,
      ),
    );

    expect(item.receiveWalletTxidHexes, [destinationWalletOrder]);
    expect(item.depositWalletTxidHex, expectedDepositWalletOrder);
    expect(item.depositWalletTxidHex, isNotNull);
    // The raw display-order hash is preserved untouched on the record-derived
    // item for status-screen rendering.
    expect(item.depositTxHash, depositDisplayOrder);
  });

  test('deposit-leg absorption follows the signed-amount rendering', () {
    SwapActivityRowItem itemWith(SwapIntentStatus status) {
      return SwapActivityRowItem(
        intentId: 'swap-absorb-${status.name}',
        providerLabel: 'NEAR Intents',
        sellAmountText: '1.5000 ZEC',
        receiveEstimateText: '105.25 USDC',
        status: status,
        direction: SwapDirection.zecToExternal,
        externalAsset: SwapAsset.usdc,
        activityTimestamp: null,
      );
    }

    // Rows that carry the signed outgoing amount absorb the Sent row.
    expect(
      swapActivityRowAbsorbsDepositLeg(itemWith(SwapIntentStatus.processing)),
      isTrue,
    );
    expect(
      swapActivityRowAbsorbsDepositLeg(itemWith(SwapIntentStatus.complete)),
      isTrue,
    );
    // Refunded and timed-out rows render the amount unsigned, so the
    // standalone Sent transaction must stay visible in the feed.
    expect(
      swapActivityRowAbsorbsDepositLeg(itemWith(SwapIntentStatus.refunded)),
      isFalse,
    );
    expect(
      swapActivityRowAbsorbsDepositLeg(itemWith(SwapIntentStatus.expired)),
      isFalse,
    );
  });

  group('legs named by any hash 1Click reported', () {
    const depositDisplay =
        '0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef';
    const refundDisplay =
        'fedcba9876543210fedcba9876543210fedcba9876543210fedcba9876543210';
    const payoutDisplay =
        'aabbccddeeff00112233445566778899aabbccddeeff00112233445566778899';
    const otherChain =
        '0xc92b81429b0cfa62bc134d82efa24e2eaa3637303697924d3b96f822618f47e4';

    SwapActivityRowItem item({
      required SwapDirection direction,
      SwapIntentStatus status = SwapIntentStatus.complete,
      List<String> origin = const [],
      required List<String> destination,
    }) => SwapActivityRowItem.fromRecord(
      SwapIntentRecord(
        id: 'swap',
        providerLabel: 'NEAR Intents',
        pairText: 'ZEC -> USDT',
        sellAmountText: '735.72314394 ZEC',
        receiveEstimateText: '507505 USDT',
        status: status,
        nextAction: 'Swap complete',
        direction: direction,
        externalAsset: SwapAsset.usdt,
        depositTxHash: direction == SwapDirection.zecToExternal
            ? depositDisplay
            : null,
        originChainTxHash: origin.firstOrNull,
        destinationChainTxHash: destination.firstOrNull,
        originChainTxHashes: origin,
        destinationChainTxHashes: destination,
      ),
    );

    rust_sync.TransactionInfo walletTx(String display, {required int delta}) =>
        rust_sync.TransactionInfo(
          txidHex: swapChainTxidToWalletTxidHex(display)!,
          minedHeight: BigInt.from(3623805),
          expiredUnmined: false,
          accountBalanceDelta: delta,
          fee: BigInt.zero,
          feeState: rust_sync.TransactionFeeState.notApplicable,
          detailsComplete: true,
          provisional: false,
          amountIncludesFee: false,
          blockTime: BigInt.from(1800000000),
          isTransparent: false,
          txKind: delta > 0 ? 'received' : 'sent',
          displayAmount: BigInt.from(delta.abs()),
          displayPool: 'shielded',
          createdTime: BigInt.from(1800000000),
        );

    final deposit = walletTx(depositDisplay, delta: -75039380105);
    final refund = walletTx(refundDisplay, delta: 1467033711);

    test('a ZEC refund listed first under the destination joins its swap', () {
      final swap = item(
        direction: SwapDirection.zecToExternal,
        origin: const [depositDisplay],
        destination: const [refundDisplay, otherChain],
      );
      final absorption = matchSwapActivityLegAbsorption(
        swapItems: [swap],
        transactions: [refund, deposit],
      );

      // The refund is the swap's unused ZEC, never its payout.
      expect(absorption.absorbs(refund), isTrue);
      expect(absorption.absorbs(deposit), isTrue);
      expect(absorption.receiveTxByIntent, isEmpty);
      expect(absorption.refundTxByIntent, {'swap': refund});
      expect(
        matchSwapRefundLegs(swapItems: [swap], transactions: [deposit, refund]),
        {'swap': refund},
      );
    });

    test('a refunded swap keeps its refund receipt beside its Sent row', () {
      final swap = item(
        direction: SwapDirection.zecToExternal,
        status: SwapIntentStatus.refunded,
        origin: const [depositDisplay],
        destination: const [refundDisplay],
      );
      final absorption = matchSwapActivityLegAbsorption(
        swapItems: [swap],
        transactions: [refund, deposit],
      );

      // Both legs stay standalone, so the debit shown has its credit.
      expect(absorption.absorbs(deposit), isFalse);
      expect(absorption.absorbs(refund), isFalse);
    });

    test('a refund filed under the origin is found as well', () {
      final swap = item(
        direction: SwapDirection.zecToExternal,
        origin: const [depositDisplay, refundDisplay],
        destination: const [otherChain],
      );
      expect(
        matchSwapRefundLegs(swapItems: [swap], transactions: [deposit, refund]),
        {'swap': refund},
      );
    });

    test('only an incoming transaction of a completed swap is its refund', () {
      final completed = item(
        direction: SwapDirection.zecToExternal,
        origin: const [depositDisplay],
        destination: const [otherChain],
      );
      expect(
        matchSwapRefundLegs(swapItems: [completed], transactions: [deposit]),
        isEmpty,
      );
      final processing = item(
        direction: SwapDirection.zecToExternal,
        status: SwapIntentStatus.processing,
        origin: const [depositDisplay],
        destination: const [refundDisplay],
      );
      expect(
        matchSwapRefundLegs(swapItems: [processing], transactions: [refund]),
        isEmpty,
      );
    });

    test('a payout listed after another chain hash is still matched', () {
      final payout = walletTx(payoutDisplay, delta: 412000000);
      final swap = item(
        direction: SwapDirection.externalToZec,
        destination: const [otherChain, payoutDisplay],
      );
      final absorption = matchSwapActivityLegAbsorption(
        swapItems: [swap],
        transactions: [payout],
      );

      expect(absorption.absorbs(payout), isTrue);
      expect(absorption.receiveTxByIntent['swap'], payout);
      expect(swap.refundWalletTxidHexes, isEmpty);
    });
  });

  test('leg absorption matches payouts and gated deposits', () {
    const receiveDisplayOrder =
        'aabbccddeeff00112233445566778899aabbccddeeff00112233445566778899';
    const depositDisplayOrder =
        '0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef';
    final receiveWalletOrder = swapChainTxidToWalletTxidHex(
      receiveDisplayOrder,
    )!;
    final depositWalletOrder = swapChainTxidToWalletTxidHex(
      depositDisplayOrder,
    )!;

    SwapActivityRowItem itemWith({
      required String id,
      required SwapIntentStatus status,
      String? destinationChainTxHash,
      String? depositTxHash,
      bool payMode = false,
      bool hasConfirmedDepositEvidence = false,
    }) {
      return SwapActivityRowItem(
        intentId: id,
        providerLabel: 'NEAR Intents',
        sellAmountText: '1.5000 ZEC',
        receiveEstimateText: '105.25 USDC',
        status: status,
        direction: destinationChainTxHash != null
            ? SwapDirection.externalToZec
            : SwapDirection.zecToExternal,
        externalAsset: SwapAsset.usdc,
        activityTimestamp: null,
        receiveWalletTxidHexes: swapChainTxidsToWalletTxidHexes([
          destinationChainTxHash,
        ]),
        depositWalletTxidHex: swapChainTxidToWalletTxidHex(depositTxHash),
        hasConfirmedDepositEvidence: hasConfirmedDepositEvidence,
        payMode: payMode,
      );
    }

    rust_sync.TransactionInfo tx(
      String txidHex, {
      bool expiredUnmined = false,
    }) {
      return rust_sync.TransactionInfo(
        txidHex: txidHex,
        minedHeight: expiredUnmined ? BigInt.zero : BigInt.from(2000000),
        expiredUnmined: expiredUnmined,
        accountBalanceDelta: 0,
        fee: BigInt.zero,
        feeState: rust_sync.TransactionFeeState.notApplicable,
        detailsComplete: true,
        provisional: false,
        amountIncludesFee: false,
        blockTime: BigInt.from(1800000000),
        isTransparent: false,
        txKind: 'sent',
        displayAmount: BigInt.from(150000000),
        displayPool: 'shielded',
        createdTime: BigInt.from(1800000000),
      );
    }

    final receiveTx = tx(receiveWalletOrder);
    final depositTx = tx(depositWalletOrder);

    // Matched payout absorbs the standalone row and feeds the sub row.
    final completed = matchSwapActivityLegAbsorption(
      swapItems: [
        itemWith(
          id: 'swap-complete',
          status: SwapIntentStatus.complete,
          destinationChainTxHash: receiveDisplayOrder,
        ),
      ],
      transactions: [receiveTx],
    );
    expect(completed.absorbs(receiveTx), isTrue);
    expect(completed.receiveTxByIntent['swap-complete'], receiveTx);

    // The deposit leg follows the signed-amount gate: in-flight absorbs,
    // refunded keeps the standalone Sent row visible.
    final inFlight = matchSwapActivityLegAbsorption(
      swapItems: [
        itemWith(
          id: 'swap-processing',
          status: SwapIntentStatus.processing,
          depositTxHash: depositDisplayOrder,
        ),
      ],
      transactions: [depositTx],
    );
    expect(inFlight.absorbs(depositTx), isTrue);
    expect(inFlight.receiveTxByIntent, isEmpty);

    final refunded = matchSwapActivityLegAbsorption(
      swapItems: [
        itemWith(
          id: 'swap-refunded',
          status: SwapIntentStatus.refunded,
          depositTxHash: depositDisplayOrder,
        ),
      ],
      transactions: [depositTx],
    );
    expect(refunded.absorbs(depositTx), isFalse);

    final expiredPayDeposit = tx(depositWalletOrder, expiredUnmined: true);
    final expiredPay = matchSwapActivityLegAbsorption(
      swapItems: [
        itemWith(
          id: 'pay-expired-unmined',
          status: SwapIntentStatus.failed,
          depositTxHash: depositDisplayOrder,
          payMode: true,
          hasConfirmedDepositEvidence: true,
        ),
      ],
      transactions: [expiredPayDeposit],
    );
    expect(expiredPay.absorbs(expiredPayDeposit), isFalse);

    // Unmatched hashes absorb nothing.
    final unmatched = matchSwapActivityLegAbsorption(
      swapItems: [
        itemWith(
          id: 'swap-unmatched',
          status: SwapIntentStatus.complete,
          destinationChainTxHash: receiveDisplayOrder,
        ),
      ],
      transactions: [depositTx],
    );
    expect(unmatched.absorbs(depositTx), isFalse);
    expect(unmatched.receiveTxByIntent, isEmpty);
  });
}
