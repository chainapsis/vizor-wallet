import 'dart:ui' show Locale;

import 'package:flutter_test/flutter_test.dart';
import 'package:zcash_wallet/src/core/formatting/address_display.dart';
import 'package:zcash_wallet/src/core/widgets/app_icon.dart';
import 'package:zcash_wallet/l10n/app_localizations.dart';
import 'package:zcash_wallet/src/features/address_book/models/address_book_contact.dart';
import 'package:zcash_wallet/src/features/swap/models/one_time_address_role.dart';
import 'package:zcash_wallet/src/features/swap/models/swap_activity_status_mapper.dart';
import 'package:zcash_wallet/src/features/swap/models/swap_detail_tooltips.dart';
import 'package:zcash_wallet/src/features/swap/models/swap_models.dart';
import 'package:zcash_wallet/src/features/swap/widgets/swap_status_page_content.dart';
import '../../support/test_l10n.dart';

void main() {
  group('unused ZEC of a completed swap that sent ZEC', () {
    final now = DateTime.utc(2026, 11, 29, 10, 30);
    const deposit =
        'ddc976b4e29b5d69217d793f5b3a4df31b0d0f7c3f2ba8fa479055abdfcc0672';
    const refund =
        '51774b6cb53b40f48c4ea8b63b62809103734160bbb1d6c63eeea8adc00fe161';
    const delivery =
        '0xc92b81429b0cfa62bc134d82efa24e2eaa3637303697924d3b96f822618f47e4';

    SwapIntent completed({
      bool payMode = false,
      String refunded = '14.67033711 ZEC',
      SwapIntentStatus status = SwapIntentStatus.complete,
      Duration since = const Duration(minutes: 10),
    }) =>
        _intent(
          status: status,
          direction: SwapDirection.zecToExternal,
          externalAsset: SwapAsset.usdc,
          depositTxHash: deposit,
          providerRefundInfo: SwapProviderRefundInfo(
            refundedAmountText: refunded,
          ),
        ).copyWith(
          payMode: payMode,
          completedAt: now.subtract(since),
          originChainTxHashes: const [deposit],
          destinationChainTxHashes: const [delivery, refund],
        );

    SwapActivityStatusPresentation present(
      SwapIntent intent, {
      String? returnTxHash,
      bool privacyModeEnabled = false,
    }) => swapActivityStatusPresentationForIntent(
      testL10n,
      _state(),
      intent,
      refundReturnTxHash: returnTxHash,
      privacyModeEnabled: privacyModeEnabled,
      now: now,
    );

    test('every hash but the deposit may name the refund', () {
      expect(swapRefundChainTxHashes(completed()), [delivery, refund]);
    });

    test('shows the amount and the return tx once the wallet holds it', () {
      final rows = present(completed(), returnTxHash: refund).details;
      final unused = _detailRow(rows, 'Unused ZEC');
      expect(unused.value, '14.67033711 ZEC');
      expect(unused.kind, SwapStatusDetailKind.refundedAmount);
      expect(unused.helpIconName, isNull);
      expect(unused.helpTooltip, testL10n.swapActivityUnusedTooltip);
      expect(_detailRow(rows, 'ZEC return tx').copyText, refund);
      // The amounts group: unused ZEC, then the fees.
      final labels = [for (final row in rows) row.label];
      expect(
        labels.indexOf('Unused ZEC'),
        labels.indexOf(testL10n.swapActivityDetailTotalFees) - 1,
      );
    });

    test('reads as returning until the wallet holds it, within the window', () {
      final returning = _detailRow(present(completed()).details, 'Unused ZEC');
      expect(returning.helpIconName, AppIcons.time);
      expect(returning.helpTooltip, testL10n.swapActivityUnusedPendingTooltip);
      expect(
        present(completed()).details.any((row) => row.label == 'ZEC return tx'),
        isFalse,
      );

      // Past the window an unmatched refund reads as reported.
      final reported = _detailRow(
        present(completed(since: swapRefundFollowUpWindow)).details,
        'Unused ZEC',
      );
      expect(reported.helpIconName, isNull);
    });

    test('shows nothing for a zero refund or a swap that did not complete', () {
      bool hasUnused(SwapIntent intent) =>
          present(intent).details.any((row) => row.label == 'Unused ZEC');
      expect(hasUnused(completed(refunded: '0 ZEC')), isFalse);
      expect(hasUnused(completed(status: SwapIntentStatus.refunded)), isFalse);
    });

    test('a payment carries its unused ZEC, masked in privacy mode', () {
      final payStatus = present(completed(payMode: true)).payStatus!;
      expect(payStatus.unusedAmountText, '14.67033711 ZEC');
      expect(payStatus.unusedReturning, isTrue);

      _expectNoRawOrMixedAmounts(
        present(completed(payMode: true), privacyModeEnabled: true),
        const ['14.67033711'],
      );
      _expectNoRawOrMixedAmounts(
        present(completed(), returnTxHash: refund, privacyModeEnabled: true),
        const ['14.67033711'],
      );
    });
  });

  for (final lookup in [
    (
      address: ' t1deposit ',
      intentHash: 'intent',
      localTx: 'local',
      originTx: 'origin',
      expected: 'https://explorer.near-intents.org/transactions/t1deposit',
    ),
    (
      address: 't1deposit',
      intentHash: null,
      localTx: null,
      originTx: null,
      expected: 'https://explorer.near-intents.org/transactions/t1deposit',
    ),
    (
      address: '  ',
      intentHash: ' intent ',
      localTx: 'local',
      originTx: 'origin',
      expected: 'https://explorer.near-intents.org/?search=intent',
    ),
    (
      address: null,
      intentHash: null,
      localTx: ' local ',
      originTx: 'origin',
      expected: 'https://explorer.near-intents.org/?search=local',
    ),
    (
      address: null,
      intentHash: null,
      localTx: '  ',
      originTx: ' origin ',
      expected: 'https://explorer.near-intents.org/?search=origin',
    ),
    (
      address: ' ',
      intentHash: ' ',
      localTx: null,
      originTx: null,
      expected: null,
    ),
  ]) {
    test('progress and detail lookups agree for ${lookup.expected}', () {
      for (final pay in [false, true]) {
        for (final status in [
          SwapIntentStatus.awaitingDeposit,
          SwapIntentStatus.processing,
          SwapIntentStatus.incompleteDeposit,
          SwapIntentStatus.complete,
        ]) {
          final presentation = swapActivityStatusPresentationForIntent(
            testL10n,
            _state(),
            _intent(
              status: status,
              direction: SwapDirection.zecToExternal,
              externalAsset: SwapAsset.usdc,
              depositAddress: lookup.address,
              nearIntentHash: lookup.intentHash,
              depositTxHash: lookup.localTx,
              originChainTxHash: lookup.originTx,
              payMode: pay,
            ),
          );
          expect(presentation.explorerUri?.toString(), lookup.expected);
          if (pay && status != SwapIntentStatus.incompleteDeposit) {
            expect(presentation.payStatus!.txIdUri, presentation.explorerUri);
          } else {
            final rows = presentation.details.where(
              (row) => row.label == 'Tx ID',
            );
            if (lookup.expected == null) {
              expect(rows, isEmpty);
            } else {
              expect(rows.single.linkUri, presentation.explorerUri);
            }
          }
        }
      }
    });
  }

  test('labels the Pay amount by outcome', () {
    expect(
      payActivityStatusAmountLabel(testL10n, PayActivityStatusPhase.inProgress),
      "You're paying",
    );
    expect(
      payActivityStatusAmountLabel(testL10n, PayActivityStatusPhase.completed),
      'You paid',
    );
    for (final phase in [
      PayActivityStatusPhase.failed,
      PayActivityStatusPhase.refunded,
    ]) {
      expect(
        payActivityStatusAmountLabel(testL10n, phase),
        'Amount',
        reason: phase.name,
      );
    }
  });

  test('labels swap headers by outcome', () {
    for (final (status, pay, receive) in [
      (SwapIntentStatus.processing, "You're paying", "You're receiving"),
      (SwapIntentStatus.complete, 'You paid', 'You received'),
      // Unsuccessful swaps must not imply delivery.
      (SwapIntentStatus.failed, 'Deposit amount', 'Expected to receive'),
      (SwapIntentStatus.refunded, 'Deposit amount', 'Expected to receive'),
    ]) {
      final presentation = swapActivityStatusPresentationForIntent(
        testL10n,
        _state(),
        _intent(
          status: status,
          direction: SwapDirection.zecToExternal,
          externalAsset: SwapAsset.usdc,
        ),
      );
      expect(presentation.payLabel, pay, reason: status.name);
      expect(presentation.receiveLabel, receive, reason: status.name);
    }
  });

  test('groups both swap legs in every amount-bearing status', () {
    for (final status in [
      SwapIntentStatus.processing,
      SwapIntentStatus.complete,
      SwapIntentStatus.failed,
      SwapIntentStatus.refunded,
      SwapIntentStatus.incompleteDeposit,
    ]) {
      final intent =
          _intent(
            status: status,
            direction: SwapDirection.zecToExternal,
            externalAsset: SwapAsset.usdc,
          ).copyWith(
            sellAmount: '12450.25 ZEC',
            receiveEstimate: '113000.000001 USDC',
          );
      final visible = swapActivityStatusPresentationForIntent(
        testL10n,
        _state(),
        intent,
      );
      expect(visible.payAmountText, '12,450.25 ZEC', reason: status.name);
      expect(
        visible.receiveAmountText,
        '113,000.000001 USDC',
        reason: status.name,
      );

      final hidden = swapActivityStatusPresentationForIntent(
        testL10n,
        _state(),
        intent,
        privacyModeEnabled: true,
      );
      expect(hidden.payAmountText, '•••••• ZEC', reason: status.name);
      expect(hidden.receiveAmountText, '•••••• USDC', reason: status.name);
    }
  });

  test('groups realised slippage amounts and keeps the percentage visible', () {
    final intent = _intent(
      status: SwapIntentStatus.complete,
      direction: SwapDirection.zecToExternal,
      externalAsset: SwapAsset.usdc,
    ).copyWith(realisedSlippageText: '1500.250001 USDC (1.5%)');

    String slippage({required bool hidden}) => _detailValue(
      swapActivityStatusPresentationForIntent(
        testL10n,
        _state(),
        intent,
        privacyModeEnabled: hidden,
      ).details,
      'Realized slippage',
    );

    expect(slippage(hidden: false), '1,500.250001 USDC (1.5%)');
    expect(slippage(hidden: true), '•••••• USDC (1.5%)');
  });

  test('a private swap names the one-time address on its ZEC side', () {
    SwapIntent intent(SwapDirection direction, {required bool private}) =>
        _intent(
          status: SwapIntentStatus.processing,
          direction: direction,
          externalAsset: SwapAsset.usdc,
        ).copyWith(privateAddress: private);

    expect(
      swapActivityStatusPresentationForIntent(
        testL10n,
        _state(),
        intent(SwapDirection.externalToZec, private: true),
      ).oneTimeAddress,
      OneTimeAddressRole.payout,
    );
    expect(
      swapActivityStatusPresentationForIntent(
        testL10n,
        _state(),
        intent(SwapDirection.zecToExternal, private: true),
      ).oneTimeAddress,
      OneTimeAddressRole.refund,
    );
    expect(
      swapActivityStatusPresentationForIntent(
        testL10n,
        _state(),
        intent(SwapDirection.externalToZec, private: false),
      ).oneTimeAddress,
      isNull,
    );
  });

  test('maps in-progress status page data from the saved swap intent', () {
    final presentation = swapActivityStatusPresentationForIntent(
      testL10n,
      _state(indicativeExternalPerZec: {SwapAsset.usdc: 70}),
      _intent(
        status: SwapIntentStatus.processing,
        direction: SwapDirection.zecToExternal,
        externalAsset: SwapAsset.usdc,
        sellAmount: '2.0000 ZEC',
        receiveEstimate: '140.00 USDC',
        depositAddress: 't1deposit-address',
        oneClickRecipient: '0xrecipient-address',
        oneClickRefundTo: 'u1refund-address',
        createdAt: DateTime.utc(2026, 5, 20, 13, 20),
      ),
      accountDetail: const SwapActivityAccountDetail(
        name: 'Shielded account',
        profilePictureId: 'profile-1',
      ),
    );

    expect(presentation.title, 'Swap in progress...');
    expect(presentation.payAsset, SwapAsset.zec);
    expect(presentation.receiveAsset, SwapAsset.usdc);
    expect(presentation.payFiatText, r'$--');
    expect(presentation.receiveFiatText, r'$--');
    expect(presentation.badgeKind, SwapStatusBadgeKind.liveQuote);
    expect(presentation.progressIndex, 2);
    expect(presentation.showTabs, isTrue);
    expect(presentation.steps.map((step) => step.title), [
      'ZEC',
      'Deposit confirmation',
      'Swap',
      'Deliver USDC',
    ]);
    // The redesigned summary carries the counterparty address line instead
    // of a details Account row.
    expect(presentation.receiveDetailText, contains('To: '));
    expect(presentation.receiveDetailText, contains('on Ethereum'));
    expect(presentation.receiveDetailCopyText, '0xrecipient-address');
    expect(presentation.payDetailCopyText, isNull);
    expect(presentation.details.any((row) => row.label == 'Account'), isFalse);
    expect(
      _detailValue(presentation.details, 'USDC recipient'),
      contains('0x'),
    );
    expect(_detailRow(presentation.details, 'Timestamp').value, isNotEmpty);
    // The wallet sends this deposit itself, and the Tx ID row already
    // carries the address.
    expect(
      presentation.details.where((row) => row.label == 'Deposit ZEC to'),
      isEmpty,
    );
    expect(
      _detailRow(presentation.details, 'Tx ID').linkUri!.pathSegments.last,
      contains('t1'),
    );
    expect(
      _detailValue(presentation.details, 'Guaranteed minimum'),
      '140.00 USDC',
    );
    expect(
      _detailRow(presentation.details, 'Swap fee').helpTooltip,
      swapFeeTooltip(testL10n),
    );
    expect(
      _detailRow(presentation.details, 'Guaranteed minimum').helpTooltip,
      swapMinimumReceiveTooltip(testL10n, 'USDC'),
    );
    expect(
      _detailRow(presentation.details, 'ZEC refund address').copyable,
      isTrue,
    );
    expect(
      _detailRow(presentation.details, 'ZEC refund address').copyText,
      'u1refund-address',
    );
  });

  test('progress steps pick their icons by kind in every language', () {
    for (final l10n in [testL10n, lookupAppLocalizations(const Locale('ko'))]) {
      for (final (direction, delivery) in [
        (SwapDirection.zecToExternal, SwapStatusStepKind.other),
        (SwapDirection.externalToZec, SwapStatusStepKind.walletDelivery),
      ]) {
        final presentation = swapActivityStatusPresentationForIntent(
          l10n,
          _state(),
          _intent(
            status: SwapIntentStatus.processing,
            direction: direction,
            externalAsset: SwapAsset.usdc,
          ),
        );
        expect(presentation.steps.map((step) => step.kind), [
          SwapStatusStepKind.other,
          SwapStatusStepKind.depositConfirmation,
          SwapStatusStepKind.swap,
          delivery,
        ], reason: '${l10n.localeName} $direction');
      }
    }
  });

  test('maps completed pay activity to the Figma status presentation', () {
    final presentation = swapActivityStatusPresentationForIntent(
      testL10n,
      _state(),
      _intent(
        status: SwapIntentStatus.complete,
        direction: SwapDirection.zecToExternal,
        externalAsset: SwapAsset.usdc,
        sellAmount: '4.0000 ZEC',
        receiveEstimate: '100.00 USDC',
        depositAddress: 't1bufatsuYMEZJ8watyV52rsNZ4CvaAzeBo',
        depositTxHash: 'zec-shielded-spend-txid',
        nearIntentHash: 'near-intent-hash-123',
        destinationChainTxHash: '0xusdc-delivery-txid',
        oneClickRecipient: '0xrecipient-address',
        totalFeesText: '0.1800 ZEC',
        completedAt: DateTime(2026, 5, 25, 13, 30),
        payMode: true,
      ),
    );

    expect(presentation.title, 'Payment complete');
    expect(presentation.statusLabel, 'Complete');
    expect(presentation.payLabel, 'You paid');
    expect(presentation.receiveLabel, 'Recipient received');
    expect(presentation.payDetailText, 'Privately, from shielded balance');
    expect(presentation.progressTabLabel, 'Payment progress');
    expect(presentation.paymentMode, isTrue);
    expect(presentation.showTabs, isFalse);
    expect(presentation.payStatus, isNotNull);
    expect(presentation.payStatus!.title(testL10n), 'Paid successfully');
    expect(presentation.payStatus!.statusLabel(testL10n), 'Completed');
    expect(presentation.payStatus!.phase, PayActivityStatusPhase.completed);
    expect(presentation.payStatus!.timestampText, '25 May, 13:30');
    expect(presentation.payStatus!.txIdText, 't1bufats...CvaAzeBo');
    expect(
      presentation.payStatus!.txIdUri,
      Uri.parse(
        'https://explorer.near-intents.org/transactions/'
        't1bufatsuYMEZJ8watyV52rsNZ4CvaAzeBo',
      ),
    );
    expect(presentation.payStatus!.convertedFromText, '4.0000 ZEC');
    // totalFeesText is an app/provider fee, not the network transaction fee.
    expect(presentation.payStatus!.transactionFeeText, 'Not reported');
    expect(presentation.steps.map((step) => step.title), [
      'Spend ZEC',
      'Convert',
      'Deliver USDC',
      'Recipient receives',
    ]);

    expect(presentation.details.map((detail) => detail.label), [
      'You paid',
      'Rate',
      'Fees',
      'Tx ID',
      'ZEC tx (shielded)',
      'USDC delivery tx',
    ]);
    expect(_detailValue(presentation.details, 'You paid'), '4.0000 ZEC');
    expect(_detailValue(presentation.details, 'Rate'), '1 ZEC = 25.00 USDC');
    expect(
      _detailRow(presentation.details, 'ZEC tx (shielded)').copyText,
      'zec-shielded-spend-txid',
    );
    expect(
      _detailRow(presentation.details, 'USDC delivery tx').copyText,
      '0xusdc-delivery-txid',
    );
    expect(_detailValue(presentation.details, 'Fees'), '0.1800 ZEC');
    expect(
      presentation.details.map((detail) => detail.label),
      isNot(contains('Timestamp')),
    );
    expect(
      presentation.details.map((detail) => detail.label),
      isNot(contains('USDC recipient')),
    );
    expect(
      presentation.details.map((detail) => detail.label),
      isNot(contains('Deposit ZEC to')),
    );
    expect(
      presentation.details.map((detail) => detail.label),
      isNot(contains('Realized slippage')),
    );
    expect(
      presentation.details.map((detail) => detail.label),
      isNot(contains('Total fees')),
    );
    expect(
      presentation.details.map((detail) => detail.label),
      isNot(contains('Refund fee')),
    );
    expect(
      presentation.details.map((detail) => detail.label),
      isNot(contains('Slippage tolerance')),
    );
    expect(
      presentation.details.map((detail) => detail.label),
      isNot(contains('Guaranteed minimum')),
    );
  });

  test('shows only the recorded refund fee after a swap is refunded', () {
    final presentation = swapActivityStatusPresentationForIntent(
      testL10n,
      _state(),
      _intent(
        status: SwapIntentStatus.refunded,
        direction: SwapDirection.externalToZec,
        externalAsset: SwapAsset.usdc,
        totalFeesText: '0.01794 USDC',
        oneClickRefundTo: '0xrefund-address',
        providerRefundInfo: const SwapProviderRefundInfo(
          depositedAmountText: '2.3 USDC',
          refundedAmountText: '2.2976 USDC',
          refundFeeText: '0.0024 USDC',
          recordedRefundFeeText: '0.0024 USDC',
        ),
      ),
    );

    expect(_detailValue(presentation.details, 'Refund fee'), '0.0024 USDC');
    expect(
      _detailValue(presentation.details, 'Refunded amount'),
      '2.2976 USDC',
    );
    expect(presentation.payLabel, 'Deposit amount');
    expect(presentation.receiveLabel, 'Expected to receive');
    expect(presentation.payDetailCopyText, '0xrefund-address');
    expect(
      presentation.details.map((detail) => detail.label),
      isNot(contains('Refund to')),
    );
    expect(
      presentation.details.map((detail) => detail.label),
      isNot(contains('Total fees')),
    );
  });

  test('keeps the refund address for a refunded ZEC-sourced swap', () {
    final presentation = swapActivityStatusPresentationForIntent(
      testL10n,
      _state(),
      _intent(
        status: SwapIntentStatus.refunded,
        direction: SwapDirection.zecToExternal,
        externalAsset: SwapAsset.usdc,
        oneClickRecipient: '0xrecipient',
        oneClickRefundTo: 'u1refund-address',
        providerRefundInfo: const SwapProviderRefundInfo(
          refundedAmountText: '0.0499 ZEC',
          recordedRefundFeeText: '0.0001 ZEC',
        ),
      ),
    );

    expect(presentation.payDetailCopyText, isNull);
    expect(
      _detailRow(presentation.details, 'Refund to').copyText,
      'u1refund-address',
    );
  });

  test('restores the refund address in the terminal swap summary', () {
    final presentation = swapActivityStatusPresentationForIntent(
      testL10n,
      _state(),
      _intent(
        status: SwapIntentStatus.failed,
        direction: SwapDirection.externalToZec,
        externalAsset: SwapAsset.usdc,
        sellAmount: '2.3 USDC',
        oneClickRefundTo: '0xrefund-address',
        fiatValueBasis: SwapFiatValueBasis(
          sellUsdUnitPrice: 1,
          capturedAt: DateTime.utc(2026, 5, 20),
        ),
      ),
    );

    expect(presentation.payDetailText, contains('Refund to:'));
    expect(presentation.payDetailCopyText, '0xrefund-address');
    expect(presentation.payLabel, 'Deposit amount');
    expect(presentation.receiveLabel, 'Expected to receive');
    expect(
      _detailRow(presentation.details, 'Refund to').copyText,
      '0xrefund-address',
    );
  });

  test('refunded Pay shows the refund without repeating the quote', () {
    final presentation = swapActivityStatusPresentationForIntent(
      testL10n,
      _state(),
      _intent(
        status: SwapIntentStatus.refunded,
        direction: SwapDirection.zecToExternal,
        externalAsset: SwapAsset.usdc,
        sellAmount: '0.05 ZEC',
        receiveEstimate: '2.3 USDC',
        oneClickRefundTo: 'u1refund-address',
        providerRefundInfo: const SwapProviderRefundInfo(
          depositedAmountText: '0.05 ZEC',
          refundedAmountText: '0.0499 ZEC',
          recordedRefundFeeText: '0.0001 ZEC',
        ),
        payMode: true,
      ),
    );

    expect(presentation.title, 'Payment refunded');
    expect(presentation.statusLabel, 'Refunded');
    expect(presentation.badgeKind, SwapStatusBadgeKind.refunded);
    expect(presentation.receiveLabel, 'Amount');
    expect(presentation.payLabel, 'You paid');
    expect(presentation.payStatus?.phase, PayActivityStatusPhase.refunded);
    expect(presentation.payStatus?.refundAddress, 'u1refund-address');
    expect(presentation.payStatus?.refundedAmountText, '0.0499 ZEC');
    expect(presentation.payStatus?.refundFeeText, '0.0001 ZEC');
    expect(presentation.details.map((row) => row.label), [
      'Refunded amount',
      'Refund fee',
      'Refund to',
    ]);
    expect(_detailValue(presentation.details, 'Refunded amount'), '0.0499 ZEC');
    expect(_detailValue(presentation.details, 'Refund fee'), '0.0001 ZEC');
  });

  test('does not show a quoted fee when a failed swap has no refund', () {
    final presentation = swapActivityStatusPresentationForIntent(
      testL10n,
      _state(),
      _intent(
        status: SwapIntentStatus.failed,
        direction: SwapDirection.externalToZec,
        externalAsset: SwapAsset.usdc,
        totalFeesText: '0.335 SOL',
        providerRefundInfo: const SwapProviderRefundInfo(
          refundedAmountText: '0 USDC',
          refundFeeText: '0.014 USDC',
          recordedRefundFeeText: '0.014 USDC',
        ),
      ),
    );

    expect(
      presentation.details.map((detail) => detail.label),
      isNot(contains('Total fees')),
    );
    expect(
      presentation.details.map((detail) => detail.label),
      isNot(contains('Refund fee')),
    );
    expect(
      presentation.details.map((detail) => detail.label),
      isNot(contains('Refunded amount')),
    );
  });

  test('maps in-progress pay activity without invented tx fees', () {
    final presentation = swapActivityStatusPresentationForIntent(
      testL10n,
      _state(),
      _intent(
        status: SwapIntentStatus.processing,
        direction: SwapDirection.zecToExternal,
        externalAsset: SwapAsset.usdc,
        sellAmount: '4.0000 ZEC',
        receiveEstimate: '100.00 USDC',
        oneClickRecipient: '0xrecipient-address',
        createdAt: DateTime(2026, 5, 25, 13, 30),
        payMode: true,
      ),
    );

    expect(presentation.title, 'Payment in progress');
    expect(presentation.statusLabel, 'Processing');
    expect(presentation.paymentMode, isTrue);
    expect(presentation.showTabs, isTrue);
    expect(presentation.payStatus, isNotNull);
    expect(presentation.payStatus!.title(testL10n), 'Pay in progress...');
    expect(presentation.payStatus!.statusLabel(testL10n), 'In progress');
    expect(presentation.payStatus!.phase, PayActivityStatusPhase.inProgress);
    expect(presentation.payStatus!.timestampText, '25 May, 13:30');
    expect(presentation.payStatus!.txIdText, 'Not reported');
    expect(presentation.payStatus!.txIdUri, isNull);
    expect(presentation.payStatus!.convertedFromText, '4.0000 ZEC');
    expect(presentation.payStatus!.transactionFeeText, 'Not reported');
    expect(
      presentation.details.map((detail) => detail.label),
      isNot(contains('Fees')),
    );
    expect(
      presentation.details.map((detail) => detail.label),
      isNot(contains('Network + conversion fees')),
    );
    expect(
      presentation.details.map((detail) => detail.value),
      isNot(contains('Included')),
    );
    expect(
      presentation.details.map((detail) => detail.value),
      isNot(contains('Included in shown rate')),
    );
    expect(
      presentation.steps.map((step) => step.lastCheckedLabel),
      everyElement(isNull),
    );
  });

  test('uses a neutral amount label for unsuccessful Pay activity', () {
    for (final status in const [
      SwapIntentStatus.incompleteDeposit,
      SwapIntentStatus.failed,
      SwapIntentStatus.refunded,
      SwapIntentStatus.expired,
    ]) {
      final presentation = swapActivityStatusPresentationForIntent(
        testL10n,
        _state(),
        _intent(
          status: status,
          direction: SwapDirection.zecToExternal,
          externalAsset: SwapAsset.usdc,
          sellAmount: '4.0000 ZEC',
          receiveEstimate: '100.00 USDC',
          oneClickRecipient: '0xrecipient-address',
          payMode: true,
        ),
      );

      expect(presentation.receiveLabel, 'Amount', reason: status.name);
    }
  });

  test('uses paid copy only when a terminal Pay moved funds', () {
    SwapActivityStatusPresentation presentation({String? depositTxHash}) {
      return swapActivityStatusPresentationForIntent(
        testL10n,
        _state(),
        _intent(
          status: SwapIntentStatus.expired,
          direction: SwapDirection.zecToExternal,
          externalAsset: SwapAsset.usdc,
          sellAmount: '4.0000 ZEC',
          receiveEstimate: '100.00 USDC',
          depositTxHash: depositTxHash,
          oneClickRecipient: '0xrecipient-address',
          payMode: true,
        ),
      );
    }

    final undeposited = presentation();
    expect(undeposited.payLabel, 'You pay');
    expect(
      undeposited.details.map((row) => row.label),
      isNot(contains('You pay')),
    );
    expect(
      undeposited.details.map((row) => row.label),
      isNot(contains('You paid')),
    );

    final deposited = presentation(depositTxHash: 'zec-deposit-txid');
    expect(deposited.payLabel, 'You paid');
    expect(
      deposited.details.map((row) => row.label),
      isNot(contains('You paid')),
    );
  });

  test(
    'partial Pay needs provider deposit evidence before showing paid copy',
    () {
      for (final status in [
        SwapIntentStatus.awaitingDeposit,
        SwapIntentStatus.expired,
        SwapIntentStatus.processing,
      ]) {
        final intent = _intent(
          status: status,
          direction: SwapDirection.zecToExternal,
          externalAsset: SwapAsset.usdc,
          depositTxHash: 'accepted-parent-rejected-deposit',
          payMode: true,
        ).copyWith(broadcastStatus: 'partial_broadcast');
        // Account deletion remains conservative about the accepted parent.
        expect(intent.hasConfirmedDepositEvidence, isTrue);
        final presentation = swapActivityStatusPresentationForIntent(
          testL10n,
          _state(),
          intent,
        );
        final paid = status == SwapIntentStatus.processing;
        expect(presentation.payLabel, paid ? 'You paid' : 'You pay');
        expect(
          presentation.details.map((row) => row.label),
          paid ? contains('You paid') : isNot(contains('You paid')),
        );
        final observed = intent.copyWith(
          originChainTxHash: 'provider-observed-deposit',
        );
        expect(
          swapActivityStatusPresentationForIntent(
            testL10n,
            _state(),
            observed,
          ).payLabel,
          'You paid',
        );
      }
    },
  );

  test('failed Pay copy requires provider-observed deposit evidence', () {
    SwapActivityStatusPresentation presentation({
      String? depositTxHash,
      String? originChainTxHash,
      String? depositedAmountText,
    }) {
      return swapActivityStatusPresentationForIntent(
        testL10n,
        _state(),
        _intent(
          status: SwapIntentStatus.failed,
          direction: SwapDirection.zecToExternal,
          externalAsset: SwapAsset.usdc,
          sellAmount: '4.0000 ZEC',
          receiveEstimate: '100.00 USDC',
          depositTxHash: depositTxHash,
          originChainTxHash: originChainTxHash,
          providerRefundInfo: depositedAmountText == null
              ? null
              : SwapProviderRefundInfo(
                  depositedAmountText: depositedAmountText,
                ),
          oneClickRecipient: '0xrecipient-address',
          payMode: true,
        ),
      );
    }

    expect(
      presentation(depositTxHash: 'local-broadcast-txid').payLabel,
      'You pay',
    );
    expect(
      presentation(originChainTxHash: 'provider-origin-txid').payLabel,
      'You paid',
    );
    expect(
      presentation(depositedAmountText: '0.7500 ZEC').payLabel,
      'You paid',
    );
    expect(presentation(depositedAmountText: '0 ZEC').payLabel, 'You pay');
  });

  test('provider deposit statuses use paid copy without a tx hash', () {
    SwapActivityStatusPresentation presentation(SwapIntentStatus status) {
      return swapActivityStatusPresentationForIntent(
        testL10n,
        _state(),
        _intent(
          status: status,
          direction: SwapDirection.zecToExternal,
          externalAsset: SwapAsset.usdc,
          sellAmount: '4.0000 ZEC',
          receiveEstimate: '100.00 USDC',
          oneClickRecipient: '0xrecipient-address',
          payMode: true,
        ),
      );
    }

    for (final status in [
      SwapIntentStatus.depositObserved,
      SwapIntentStatus.processing,
      SwapIntentStatus.incompleteDeposit,
      SwapIntentStatus.refunded,
    ]) {
      final result = presentation(status);
      expect(result.payLabel, 'You paid', reason: status.name);
      final paidDetail = result.details.map((row) => row.label);
      if (status == SwapIntentStatus.refunded) {
        expect(paidDetail, isNot(contains('You paid')));
      } else {
        expect(paidDetail, contains('You paid'));
      }
    }
  });

  test('adds an explorer row while retaining the copyable source tx', () {
    final presentation = swapActivityStatusPresentationForIntent(
      testL10n,
      _state(),
      _intent(
        status: SwapIntentStatus.processing,
        direction: SwapDirection.zecToExternal,
        externalAsset: SwapAsset.usdc,
        depositAddress: 't1provider-deposit',
        nearIntentHash: 'intent-hash-123',
        originChainTxHash: 'zec-origin-txid',
      ),
    );

    final txId = _detailRow(presentation.details, 'Tx ID');
    expect(txId.linkUri, presentation.explorerUri);
    expect(
      txId.linkUri.toString(),
      'https://explorer.near-intents.org/transactions/t1provider-deposit',
    );
    final source = _detailRow(presentation.details, 'ZEC deposit tx');
    expect(source.copyable, isTrue);
    expect(source.copyText, 'zec-origin-txid');
    expect(source.linkUri, isNull);
  });

  test('adds address book labels to matching address detail rows', () {
    const recipientAddress = '0x52908400098527886E0F7030069857D2E4169EE7';
    final presentation = swapActivityStatusPresentationForIntent(
      testL10n,
      _state(),
      _intent(
        status: SwapIntentStatus.processing,
        direction: SwapDirection.zecToExternal,
        externalAsset: SwapAsset.usdc,
        depositAddress: 't1deposit-address',
        oneClickRecipient: recipientAddress,
        oneClickRefundTo: 'u1refund-address',
      ),
      addressBookContacts: [
        _contact(
          label: 'Treasury',
          network: AddressBookNetwork.ethereum,
          address: recipientAddress.toLowerCase(),
        ),
        _contact(
          label: 'Refund safe',
          network: AddressBookNetwork.zcash,
          address: 'u1refund-address',
        ),
      ],
    );

    final recipient = _detailRow(presentation.details, 'USDC recipient');
    expect(recipient.value, contains('0x'));
    expect(recipient.copyText, recipientAddress);
    expect(recipient.addressBookLabel, 'Treasury');
    expect(recipient.addressNetwork, AddressBookNetwork.ethereum);

    final refund = _detailRow(presentation.details, 'ZEC refund address');
    expect(refund.value, contains('u1'));
    expect(refund.copyText, 'u1refund-address');
    expect(refund.addressBookLabel, 'Refund safe');
    expect(refund.addressNetwork, AddressBookNetwork.zcash);

    expect(
      presentation.details.where((row) => row.label == 'Deposit ZEC to'),
      isEmpty,
    );

    // The nickname is folded into the address row, not emitted as a separate
    // empty-label row.
    expect(presentation.details.where((row) => row.label.isEmpty), isEmpty);
  });

  test('adds a labeled recipient row to terminal swap details', () {
    const recipientAddress = '0x52908400098527886e0f7030069857d2e4169ee7';
    final presentation = swapActivityStatusPresentationForIntent(
      testL10n,
      _state(),
      _intent(
        status: SwapIntentStatus.complete,
        direction: SwapDirection.zecToExternal,
        externalAsset: SwapAsset.usdc,
        depositAddress: 't1deposit-address',
        oneClickRecipient: recipientAddress,
        completedAt: DateTime.utc(2026, 5, 25, 13, 30),
      ),
      addressBookContacts: [
        _contact(
          label: 'Treasury',
          network: AddressBookNetwork.ethereum,
          address: recipientAddress,
        ),
      ],
    );

    // Terminal details follow the completed layout: the recipient lives in
    // the summary's address line, and the deposit tx row links out to the
    // NEAR Intents explorer.
    expect(presentation.receiveDetailText, contains('To: '));
    expect(presentation.receiveDetailCopyText, recipientAddress);
    expect(presentation.statusLabel, isNotEmpty);
    expect(
      presentation.details.any((row) => row.label == 'USDC recipient'),
      isFalse,
    );
    expect(_detailRow(presentation.details, 'Timestamp').value, isNotEmpty);
    final fees = _detailRow(presentation.details, 'Total fees');
    expect(fees.helpTooltip, swapTotalFeesTooltip(testL10n));
    expect(presentation.details.last.label, 'Total fees');
  });

  test('summary header lines carry the matched contact name', () {
    const recipientAddress = '0x52908400098527886e0f7030069857d2e4169ee7';
    final sending = swapActivityStatusPresentationForIntent(
      testL10n,
      _state(),
      _intent(
        status: SwapIntentStatus.processing,
        direction: SwapDirection.zecToExternal,
        externalAsset: SwapAsset.usdc,
        oneClickRecipient: recipientAddress,
      ),
      addressBookContacts: [
        _contact(
          label: 'Treasury',
          network: AddressBookNetwork.ethereum,
          address: recipientAddress,
        ),
      ],
    );
    expect(sending.receiveDetailText, startsWith('To: Treasury ('));
    expect(sending.receiveDetailText, contains('on Ethereum'));
    expect(sending.receiveDetailCopyText, recipientAddress);
    // The line keeps its parts, so a narrow summary can drop the name or the
    // chain instead of cutting the address.
    expect(sending.receiveDetailAddress?.label, 'Treasury');
    expect(sending.receiveDetailAddress?.before, 'To: ');
    expect(sending.receiveDetailAddress?.after, ' on Ethereum');
    expect(sending.receiveDetailAddress?.text, sending.receiveDetailText);

    final depositing = swapActivityStatusPresentationForIntent(
      testL10n,
      _state(),
      _intent(
        status: SwapIntentStatus.awaitingExternalDeposit,
        direction: SwapDirection.externalToZec,
        externalAsset: SwapAsset.usdc,
        oneClickRefundTo: recipientAddress,
      ),
      addressBookContacts: [
        _contact(
          label: 'Treasury',
          network: AddressBookNetwork.ethereum,
          address: recipientAddress,
        ),
      ],
    );
    expect(depositing.payDetailText, startsWith('Refund to: Treasury ('));
    expect(depositing.payDetailCopyText, recipientAddress);
    expect(depositing.payDetailAddress?.label, 'Treasury');
    expect(depositing.payDetailAddress?.text, depositing.payDetailText);
  });

  test('selected contact id distinguishes duplicate Activity labels', () {
    const address = '0x52908400098527886e0f7030069857d2e4169ee7';
    final contacts = [
      _contact(
        label: 'First',
        network: AddressBookNetwork.ethereum,
        address: address,
      ),
      _contact(
        label: 'Second',
        network: AddressBookNetwork.ethereum,
        address: address,
      ),
    ];

    final sending = swapActivityStatusPresentationForIntent(
      testL10n,
      _state(),
      _intent(
        status: SwapIntentStatus.processing,
        direction: SwapDirection.zecToExternal,
        externalAsset: SwapAsset.usdc,
        oneClickRecipient: address,
        userExternalContactId: 'contact_Second',
      ),
      addressBookContacts: contacts,
    );
    expect(sending.receiveDetailText, startsWith('To: Second ('));
    expect(
      _detailRow(sending.details, 'USDC recipient').addressBookLabel,
      'Second',
    );

    final depositing = swapActivityStatusPresentationForIntent(
      testL10n,
      _state(),
      _intent(
        status: SwapIntentStatus.awaitingExternalDeposit,
        direction: SwapDirection.externalToZec,
        externalAsset: SwapAsset.usdc,
        pair: 'USDC -> ZEC',
        oneClickRefundTo: address,
        userExternalContactId: 'contact_Second',
      ),
      addressBookContacts: contacts,
    );
    expect(depositing.payDetailText, startsWith('Refund to: Second ('));
    expect(
      _detailRow(depositing.details, 'USDC refund address').addressBookLabel,
      'Second',
    );

    final legacy = swapActivityStatusPresentationForIntent(
      testL10n,
      _state(),
      _intent(
        status: SwapIntentStatus.processing,
        direction: SwapDirection.zecToExternal,
        externalAsset: SwapAsset.usdc,
        oneClickRecipient: address,
      ),
      addressBookContacts: contacts,
    );
    expect(legacy.receiveDetailText, startsWith('To: First ('));

    final staleSelection = swapActivityStatusPresentationForIntent(
      testL10n,
      _state(),
      _intent(
        status: SwapIntentStatus.processing,
        direction: SwapDirection.zecToExternal,
        externalAsset: SwapAsset.usdc,
        oneClickRecipient: address,
        userExternalContactId: 'deleted-contact',
      ),
      addressBookContacts: contacts,
    );
    expect(staleSelection.receiveDetailText, isNot(contains('First')));
    expect(staleSelection.receiveDetailText, isNot(contains('Second')));
    expect(
      _detailRow(staleSelection.details, 'USDC recipient').addressBookLabel,
      isNull,
    );
  });

  test('EVM contact saved on another chain labels the address row', () {
    const recipientAddress = '0x52908400098527886e0f7030069857d2e4169ee7';
    final presentation = swapActivityStatusPresentationForIntent(
      testL10n,
      _state(),
      _intent(
        status: SwapIntentStatus.processing,
        direction: SwapDirection.zecToExternal,
        externalAsset: SwapAsset.usdc,
        oneClickRecipient: recipientAddress,
      ),
      addressBookContacts: [
        _contact(
          label: 'Polygon Treasury',
          network: AddressBookNetwork.polygon,
          address: recipientAddress,
        ),
      ],
    );

    final recipient = _detailRow(presentation.details, 'USDC recipient');
    expect(recipient.addressBookLabel, 'Polygon Treasury');
    expect(
      presentation.receiveDetailText,
      startsWith('To: Polygon Treasury ('),
    );
  });

  test('terminal Tx ID row links out and the deposit tx row copies', () {
    final presentation = swapActivityStatusPresentationForIntent(
      testL10n,
      _state(),
      _intent(
        status: SwapIntentStatus.complete,
        direction: SwapDirection.externalToZec,
        externalAsset: SwapAsset.usdc,
        pair: 'USDC -> ZEC',
        depositAddress: '0xdeposit-address',
        originChainTxHash: '0xdeadbeefdeadbeefdeadbeef',
      ),
    );

    final txRow = _detailRow(presentation.details, 'USDC deposit tx');
    expect(txRow.copyText, '0xdeadbeefdeadbeefdeadbeef');
    expect(txRow.copyable, isTrue);
    expect(txRow.linkUri, isNull);

    final idRow = _detailRow(presentation.details, 'Tx ID');
    expect(idRow.linkUri!.host, 'explorer.near-intents.org');
    expect(idRow.linkUri!.pathSegments, ['transactions', '0xdeposit-address']);
  });

  test('a deposit still to send from another wallet shows its address', () {
    SwapActivityStatusPresentation at(SwapIntentStatus status) =>
        swapActivityStatusPresentationForIntent(
          testL10n,
          _state(),
          _intent(
            status: status,
            direction: SwapDirection.externalToZec,
            externalAsset: SwapAsset.usdc,
            pair: 'USDC -> ZEC',
            depositAddress: '0xdeposit-address',
          ),
        );
    bool shows(SwapIntentStatus status) =>
        at(status).details.any((row) => row.label == 'Deposit USDC to');

    expect(shows(SwapIntentStatus.awaitingExternalDeposit), isTrue);
    expect(shows(SwapIntentStatus.depositObserved), isFalse);
    expect(shows(SwapIntentStatus.processing), isFalse);
  });

  test('a completed confidential swap keeps the delivery tx hash', () {
    SwapActivityStatusPresentation of({required bool confidential}) =>
        swapActivityStatusPresentationForIntent(
          testL10n,
          _state(),
          _intent(
            status: SwapIntentStatus.complete,
            direction: SwapDirection.zecToExternal,
            externalAsset: SwapAsset.usdc,
            depositAddress: 't1deposit-address',
            confidential: confidential,
          ).copyWith(destinationChainTxHash: '0xdelivered'),
        );

    expect(
      _detailRow(of(confidential: true).details, 'USDC delivery tx').copyText,
      '0xdelivered',
    );
    expect(
      of(
        confidential: false,
      ).details.where((row) => row.label == 'USDC delivery tx'),
      isEmpty,
    );
  });

  test('confidential status keeps tx values without explorer links', () {
    final swap = swapActivityStatusPresentationForIntent(
      testL10n,
      _state(),
      _intent(
        status: SwapIntentStatus.complete,
        direction: SwapDirection.externalToZec,
        externalAsset: SwapAsset.usdc,
        pair: 'USDC -> ZEC',
        depositAddress: '0xdeposit-address',
        originChainTxHash: '0xdeadbeefdeadbeefdeadbeef',
        confidential: true,
      ),
    );
    final txRow = _detailRow(swap.details, 'USDC deposit tx');
    expect(txRow.copyText, '0xdeadbeefdeadbeefdeadbeef');
    expect(txRow.linkUri, isNull);
    // The progress card explains the missing link from this flag.
    expect(swap.explorerUri, isNull);
    expect(swap.confidential, isTrue);

    final pay = swapActivityStatusPresentationForIntent(
      testL10n,
      _state(),
      _intent(
        status: SwapIntentStatus.complete,
        direction: SwapDirection.zecToExternal,
        externalAsset: SwapAsset.usdc,
        depositAddress: 't1bufatsuYMEZJ8watyV52rsNZ4CvaAzeBo',
        depositTxHash: 'zec-shielded-spend-txid',
        nearIntentHash: 'near-intent-hash-123',
        payMode: true,
        confidential: true,
      ),
    );
    expect(pay.payStatus!.txIdText, 't1bufats...CvaAzeBo');
    expect(pay.payStatus!.txIdUri, isNull);
    expect(pay.payStatus!.txIdCopyText, 't1bufatsuYMEZJ8watyV52rsNZ4CvaAzeBo');
  });

  test(
    'uses captured fiat basis instead of current pricing for status summary',
    () {
      final presentation = swapActivityStatusPresentationForIntent(
        testL10n,
        _state(indicativeExternalPerZec: {SwapAsset.usdc: 200}),
        _intent(
          status: SwapIntentStatus.complete,
          direction: SwapDirection.zecToExternal,
          externalAsset: SwapAsset.usdc,
          sellAmount: '2.0000 ZEC',
          receiveEstimate: '123.45 USDC',
          fiatValueBasis: SwapFiatValueBasis(
            sellUsdUnitPrice: 70,
            receiveUsdUnitPrice: 1,
            capturedAt: DateTime.utc(2026, 5, 7, 10),
          ),
        ),
      );

      expect(presentation.payFiatText, r'$140.00');
      expect(presentation.receiveFiatText, r'$123.45');
    },
  );

  test('does not recalculate missing captured fiat sides with live prices', () {
    final presentation = swapActivityStatusPresentationForIntent(
      testL10n,
      _state(indicativeExternalPerZec: {SwapAsset.usdc: 200}),
      _intent(
        status: SwapIntentStatus.complete,
        direction: SwapDirection.zecToExternal,
        externalAsset: SwapAsset.usdc,
        sellAmount: '2.0000 ZEC',
        receiveEstimate: '123.45 USDC',
        fiatValueBasis: SwapFiatValueBasis(
          sellUsdUnitPrice: 70,
          capturedAt: DateTime.utc(2026, 5, 7, 10),
        ),
      ),
    );

    expect(presentation.payFiatText, r'$140.00');
    expect(presentation.receiveFiatText, r'$--');
  });

  test('keeps terminal failure details compact and final', () {
    final presentation = swapActivityStatusPresentationForIntent(
      testL10n,
      _state(),
      _intent(
        status: SwapIntentStatus.failed,
        direction: SwapDirection.zecToExternal,
        externalAsset: SwapAsset.usdc,
        totalFeesText: '0.00002 ZEC',
        realisedSlippageText: '0.01 USDC (0.01%)',
        oneClickRefundTo: 'u1refund-address',
        completedAt: DateTime(2026, 5, 7, 10, 30),
      ),
    );

    expect(presentation.title, 'Swap failed');
    expect(presentation.badgeKind, SwapStatusBadgeKind.failed);
    expect(presentation.progressIndex, 3);
    expect(presentation.showTabs, isFalse);
    expect(
      presentation.details.map((detail) => detail.label),
      isNot(contains('Total fees')),
    );
    expect(
      presentation.details.map((detail) => detail.label),
      isNot(contains('Realized slippage')),
    );
    expect(_detailValue(presentation.details, 'Refund to'), contains('u1'));
    expect(_detailRow(presentation.details, 'Refund to').copyable, isTrue);
    expect(
      _detailRow(presentation.details, 'Refund to').copyText,
      'u1refund-address',
    );
    expect(
      _detailValue(presentation.details, 'Timestamp'),
      'May 7, 2026 10:30',
    );
  });

  test('marks external source refund addresses copyable', () {
    final presentation = swapActivityStatusPresentationForIntent(
      testL10n,
      _state(indicativeExternalPerZec: {SwapAsset.usdc: 70}),
      _intent(
        status: SwapIntentStatus.awaitingExternalDeposit,
        direction: SwapDirection.externalToZec,
        externalAsset: SwapAsset.usdc,
        pair: 'USDC -> ZEC',
        depositAddress: '0xdeposit-address',
        oneClickRefundTo: '0xrefund-address',
      ),
    );

    final row = _detailRow(presentation.details, 'USDC refund address');
    expect(row.value, contains('0x'));
    expect(row.copyable, isTrue);
    expect(row.copyText, '0xrefund-address');
  });

  test('separates incomplete deposits from terminal failures', () {
    final deadline = DateTime(2026, 5, 7, 12);
    final presentation = swapActivityStatusPresentationForIntent(
      testL10n,
      _state(),
      _intent(
        status: SwapIntentStatus.incompleteDeposit,
        direction: SwapDirection.externalToZec,
        externalAsset: SwapAsset.usdc,
        pair: 'USDC -> ZEC',
        sellAmount: '100.00 USDC',
        receiveEstimate: '1.4250 ZEC',
        depositAddress: '0xdeposit-address',
        depositMemo: 'memo-7',
        oneClickRecipient: 'u1recipient-address',
        oneClickRefundTo: '0xrefund-address',
        providerRefundInfo: const SwapProviderRefundInfo(
          depositedAmountText: '60.00 USDC',
          refundFeeText: '0.25 USDC',
        ),
        depositDeadline: deadline,
        nextAction: 'Deposit is below the quoted amount',
      ),
    );

    expect(presentation.title, 'Incomplete deposit');
    expect(presentation.badgeKind, SwapStatusBadgeKind.warning);
    expect(presentation.showTabs, isTrue);
    expect(
      _detailValue(presentation.details, 'Required deposit'),
      '100.00 USDC',
    );
    expect(
      _detailValue(presentation.details, 'Detected deposit'),
      '60.00 USDC',
    );
    expect(_detailValue(presentation.details, 'Missing deposit'), '40 USDC');
    expect(_detailValue(presentation.details, 'Memo'), 'memo-7');
    expect(
      _detailValue(presentation.details, 'Deposit USDC to'),
      truncatedAddress('0xdeposit-address'),
    );
    expect(_detailValue(presentation.details, 'Refund fee'), '0.25 USDC');
    expect(
      _detailValue(presentation.details, 'Deposit deadline'),
      'May 7, 2026 12:00',
    );
    expect(
      presentation.details.map((detail) => detail.label),
      isNot(contains('Guaranteed minimum')),
    );
    expect(
      presentation.details.map((detail) => detail.label),
      isNot(contains('Swap fee')),
    );
  });

  test('uses provider minimum deposit for flex-input incomplete deposits', () {
    final presentation = swapActivityStatusPresentationForIntent(
      testL10n,
      _state(),
      _intent(
        status: SwapIntentStatus.incompleteDeposit,
        direction: SwapDirection.externalToZec,
        externalAsset: SwapAsset.usdc,
        pair: 'USDC -> ZEC',
        sellAmount: '140.35 USDC',
        receiveEstimate: '2 ZEC',
        depositAddress: '0xdeposit-address',
        oneClickRecipient: 'u1recipient-address',
        oneClickRefundTo: '0xrefund-address',
        providerRefundInfo: const SwapProviderRefundInfo(
          minimumDepositText: '139.65 USDC',
          depositedAmountText: '139.00 USDC',
        ),
        nextAction: 'Deposit is below the minimum amount',
      ),
    );

    expect(
      _detailValue(presentation.details, 'Required deposit'),
      '139.65 USDC',
    );
    expect(
      _detailValue(presentation.details, 'Detected deposit'),
      '139.00 USDC',
    );
    expect(_detailValue(presentation.details, 'Missing deposit'), '0.65 USDC');
  });

  test('privacy mode masks incomplete deposit amounts in their own asset', () {
    final deadline = DateTime(2026, 5, 7, 12);
    final presentation = swapActivityStatusPresentationForIntent(
      testL10n,
      _state(),
      _intent(
        status: SwapIntentStatus.incompleteDeposit,
        direction: SwapDirection.externalToZec,
        externalAsset: SwapAsset.usdc,
        pair: 'USDC -> ZEC',
        sellAmount: '100.00 USDC',
        receiveEstimate: '1.4250 ZEC',
        depositAddress: '0xdeposit-address',
        depositMemo: 'memo-7',
        oneClickRefundTo: '0xrefund-address',
        providerRefundInfo: const SwapProviderRefundInfo(
          depositedAmountText: '60.00 USDC',
          refundFeeText: '0.25 USDC',
        ),
        depositDeadline: deadline,
      ),
      privacyModeEnabled: true,
    );

    expect(presentation.payAmountText, '•••••• USDC');
    expect(presentation.receiveAmountText, '•••••• ZEC');
    // The missing amount is still derived from the real values.
    for (final label in [
      'Required deposit',
      'Detected deposit',
      'Missing deposit',
      'Refund fee',
    ]) {
      expect(_detailValue(presentation.details, label), '•••••• USDC');
    }
    expect(_detailValue(presentation.details, 'Memo'), 'memo-7');
    expect(
      _detailValue(presentation.details, 'Deposit USDC to'),
      truncatedAddress('0xdeposit-address'),
    );
    expect(
      _detailValue(presentation.details, 'Deposit deadline'),
      'May 7, 2026 12:00',
    );
    _expectNoRawOrMixedAmounts(presentation, ['100.00', '1.425', '60', '40']);
  });

  test('privacy mode keeps fixed copy, placeholders, rate and slippage', () {
    final inProgress = swapActivityStatusPresentationForIntent(
      testL10n,
      _state(),
      _intent(
        status: SwapIntentStatus.processing,
        direction: SwapDirection.zecToExternal,
        externalAsset: SwapAsset.usdc,
      ).copyWith(slippageToleranceText: '1.5%'),
      privacyModeEnabled: true,
    );
    expect(inProgress.payFiatText, r'$--');
    expect(inProgress.receiveFiatText, r'$--');
    expect(
      _detailValue(inProgress.details, 'Swap fee'),
      'Included in shown rate',
    );
    expect(_detailValue(inProgress.details, 'Slippage tolerance'), '1.5%');
    expect(
      _detailValue(inProgress.details, 'Guaranteed minimum'),
      '•••••• USDC',
    );
    _expectNoRawOrMixedAmounts(inProgress, ['2.0000', '140.00']);

    final pay = swapActivityStatusPresentationForIntent(
      testL10n,
      _state(),
      _intent(
        status: SwapIntentStatus.processing,
        direction: SwapDirection.zecToExternal,
        externalAsset: SwapAsset.usdc,
        oneClickRecipient: '0xrecipient-address',
        totalFeesText: '0.0040 ZEC',
        payMode: true,
      ),
      privacyModeEnabled: true,
    );
    expect(pay.payStatus!.convertedFromText, '•••••• ZEC');
    // No confirmed deposit fee yet: fixed copy, nothing to mask.
    expect(pay.payStatus!.transactionFeeText, 'Not reported');
    expect(_detailValue(pay.details, 'Rate'), '1 ZEC = 70.00 USDC');
    expect(_detailValue(pay.details, 'You paid'), '•••••• ZEC');
    expect(
      _detailValue(pay.details, 'Network + conversion fees'),
      '•••••• ZEC',
    );
    _expectNoRawOrMixedAmounts(pay, ['2.0000', '140.00', '0.0040']);
  });

  test('maps deposit instructions by swap direction', () {
    final zecInstruction = SwapActivityDepositInstruction.fromIntent(
      testL10n,
      _intent(
        status: SwapIntentStatus.awaitingDeposit,
        direction: SwapDirection.zecToExternal,
        externalAsset: SwapAsset.usdc,
        depositAddress: 't1deposit-address',
        depositMemo: 'memo-1',
      ),
    );

    expect(zecInstruction?.sendLabel, 'Send ZEC');
    expect(zecInstruction?.depositSymbol, 'ZEC');
    expect(zecInstruction?.depositAddressLabel, 'ZEC deposit');
    expect(zecInstruction?.memo, 'memo-1');
    expect(zecInstruction?.qr, isNull);

    final externalInstruction = SwapActivityDepositInstruction.fromIntent(
      testL10n,
      _intent(
        status: SwapIntentStatus.awaitingExternalDeposit,
        direction: SwapDirection.externalToZec,
        externalAsset: SwapAsset.usdc,
        depositAddress: '0xdeposit-address',
      ),
    );

    expect(externalInstruction?.sendLabel, 'Send USDC from source chain');
    expect(externalInstruction?.depositSymbol, 'USDC');
    expect(externalInstruction?.depositAddressLabel, 'USDC source deposit');
    expect(externalInstruction?.qr?.railLabel, 'Ethereum USDC');
    expect(externalInstruction?.qr?.reuseWarning, 'Do not reuse this address');
    expect(externalInstruction?.txHashLabel, 'USDC deposit tx hash');
    expect(externalInstruction?.qr, isNotNull);
  });

  test('maps deposit page and refresh predicates', () {
    final externalAwaiting = _intent(
      status: SwapIntentStatus.awaitingExternalDeposit,
      direction: SwapDirection.externalToZec,
      externalAsset: SwapAsset.usdc,
      depositAddress: '0xdeposit-address',
    );
    expect(swapActivityShowsExternalDepositPage(externalAwaiting), isTrue);
    expect(
      swapActivityShowsDepositPage(externalAwaiting, intentIsHardware: false),
      isTrue,
    );

    final hardwareAwaiting = _intent(
      status: SwapIntentStatus.awaitingDeposit,
      direction: SwapDirection.zecToExternal,
      externalAsset: SwapAsset.usdc,
      depositAddress: 't1deposit-address',
    );
    expect(
      swapActivityShowsHardwareZecDepositPage(
        hardwareAwaiting,
        intentIsHardware: true,
      ),
      isTrue,
    );
    expect(
      swapActivityShowsHardwareZecDepositPage(
        hardwareAwaiting,
        intentIsHardware: false,
      ),
      isFalse,
    );

    final broadcasted = _intent(
      status: SwapIntentStatus.awaitingDeposit,
      direction: SwapDirection.zecToExternal,
      externalAsset: SwapAsset.usdc,
      depositAddress: 't1deposit-address',
      depositTxHash: 'zec-deposit-txid',
    );
    expect(
      swapActivityShowsHardwareZecDepositPage(
        broadcasted,
        intentIsHardware: true,
      ),
      isFalse,
    );

    final expired = _intent(
      status: SwapIntentStatus.expired,
      direction: SwapDirection.zecToExternal,
      externalAsset: SwapAsset.usdc,
    );
    expect(
      SwapActivityDepositInstruction.fromIntent(testL10n, expired),
      isNull,
    );
    expect(
      swapActivityShowsDepositPage(expired, intentIsHardware: false),
      isTrue,
    );

    expect(canRefreshSwapIntentStatus(SwapIntentStatus.complete), false);
    expect(canRefreshSwapIntentStatus(SwapIntentStatus.failed), true);
  });

  test(
    'swapActivityShowsExternalDepositPage returns false once depositClaimedAt is set',
    () {
      final base = _intent(
        status: SwapIntentStatus.awaitingExternalDeposit,
        direction: SwapDirection.externalToZec,
        externalAsset: SwapAsset.usdc,
        depositAddress: '0xdeposit-address',
      );
      expect(swapActivityShowsExternalDepositPage(base), isTrue);

      final claimed = base.copyWith(
        depositClaimedAt: DateTime.utc(2026, 5, 29, 12),
      );
      expect(swapActivityShowsExternalDepositPage(claimed), isFalse);
    },
  );

  test(
    'claimed external deposit waits for the provider before it is deposited',
    () {
      final awaiting = _intent(
        status: SwapIntentStatus.awaitingExternalDeposit,
        direction: SwapDirection.externalToZec,
        externalAsset: SwapAsset.usdc,
        pair: 'USDC -> ZEC',
        depositAddress: '0xdeposit-address',
      );
      expect(
        swapActivityStatusPresentationForIntent(
          testL10n,
          _state(),
          awaiting,
        ).progressIndex,
        0,
      );

      // The user's tap alone keeps the first step active, as sent.
      final claimed = awaiting.copyWith(
        depositClaimedAt: DateTime.utc(2026, 5, 29, 12),
      );
      final claimedPresentation = swapActivityStatusPresentationForIntent(
        testL10n,
        _state(),
        claimed,
      );
      expect(claimedPresentation.progressIndex, 0);
      final sent = claimedPresentation.steps.first;
      expect(sent.titleForState(SwapStatusStepState.active), 'USDC sent');
      expect(
        sent.description,
        'Waiting for NEAR Intents to detect your deposit.',
      );
      // The step after it waits with an hourglass, not a check.
      expect(
        claimedPresentation.steps[1].kind,
        SwapStatusStepKind.depositConfirmation,
      );

      // Only the provider seeing the deposit completes the step.
      final observed = swapActivityStatusPresentationForIntent(
        testL10n,
        _state(),
        claimed.copyWith(status: SwapIntentStatus.depositObserved),
      );
      expect(observed.progressIndex, 1);
      expect(
        observed.steps.first.titleForState(SwapStatusStepState.complete),
        'USDC Deposited',
      );
    },
  );

  test('status details keep the deposit memo reachable after a claim', () {
    final claimed = _intent(
      status: SwapIntentStatus.awaitingExternalDeposit,
      direction: SwapDirection.externalToZec,
      externalAsset: SwapAsset.usdc,
      pair: 'USDC -> ZEC',
      depositAddress: '0xdeposit-address',
      depositMemo: 'required-memo-123',
    ).copyWith(depositClaimedAt: DateTime.utc(2026, 5, 29, 12));
    final memo = _detailRow(
      swapActivityStatusPresentationForIntent(
        testL10n,
        _state(),
        claimed,
      ).details,
      'Memo',
    );
    expect(memo.value, 'required-memo-123');
    expect(memo.copyable, isTrue);
    expect(memo.copyText, 'required-memo-123');
  });
}

SwapState _state({Map<SwapAsset, double> indicativeExternalPerZec = const {}}) {
  return SwapState(
    direction: SwapDirection.zecToExternal,
    amountText: '',
    receiveAmountText: '',
    destinationText: '',
    externalAsset: SwapAsset.usdc,
    reviewVisible: false,
    intents: const [],
    indicativeExternalPerZec: indicativeExternalPerZec,
  );
}

SwapIntent _intent({
  required SwapIntentStatus status,
  required SwapDirection direction,
  required SwapAsset externalAsset,
  String pair = 'ZEC -> USDC',
  String sellAmount = '2.0000 ZEC',
  String receiveEstimate = '140.00 USDC',
  String? depositAddress,
  String? depositMemo,
  String? depositTxHash,
  String? nearIntentHash,
  String? originChainTxHash,
  String? destinationChainTxHash,
  String? totalFeesText,
  String? realisedSlippageText,
  String? oneClickRecipient,
  String? oneClickRefundTo,
  String? providerStatusRaw,
  String? nextAction,
  SwapProviderRefundInfo? providerRefundInfo,
  SwapFiatValueBasis? fiatValueBasis,
  DateTime? depositDeadline,
  DateTime? createdAt,
  DateTime? completedAt,
  bool payMode = false,
  bool confidential = false,
  String? userExternalContactId,
}) {
  return SwapIntent(
    id: 'swap-activity',
    pair: pair,
    sellAmount: sellAmount,
    receiveEstimate: receiveEstimate,
    provider: 'NEAR Intents',
    status: status,
    nextAction: nextAction ?? 'Next action',
    direction: direction,
    externalAsset: externalAsset,
    depositAddress: depositAddress,
    depositMemo: depositMemo,
    depositTxHash: depositTxHash,
    totalFeesText: totalFeesText,
    realisedSlippageText: realisedSlippageText,
    minimumReceiveText: receiveEstimate,
    nearIntentHash: nearIntentHash,
    originChainTxHash: originChainTxHash,
    destinationChainTxHash: destinationChainTxHash,
    oneClickRecipient: oneClickRecipient,
    oneClickRefundTo: oneClickRefundTo,
    providerStatusRaw: providerStatusRaw,
    providerRefundInfo: providerRefundInfo,
    fiatValueBasis: fiatValueBasis,
    depositDeadline: depositDeadline,
    payMode: payMode,
    confidential: confidential,
    userExternalContactId: userExternalContactId,
    createdAt: createdAt,
    completedAt: completedAt,
  );
}

String _detailValue(List<SwapStatusDetailRowData> rows, String label) {
  return _detailRow(rows, label).value;
}

/// Every display string of [presentation] hides [rawAmounts] and never pairs
/// two symbols (`•••••• ZEC ZEC`) or labels one leg with another's symbol.
void _expectNoRawOrMixedAmounts(
  SwapActivityStatusPresentation presentation,
  List<String> rawAmounts,
) {
  final payStatus = presentation.payStatus;
  final texts = [
    presentation.payAmountText,
    presentation.receiveAmountText,
    presentation.payFiatText,
    presentation.receiveFiatText,
    presentation.payDetailText,
    presentation.receiveDetailText,
    for (final row in presentation.details) row.value,
    if (payStatus != null) ...[
      payStatus.convertedFromText,
      payStatus.transactionFeeText,
      ?payStatus.refundedAmountText,
      ?payStatus.refundFeeText,
      ?payStatus.unusedAmountText,
    ],
  ];
  final mixed = RegExp(r'\b(ZEC|USDC) (ZEC|USDC)\b');
  for (final text in texts) {
    expect(text, isNot(matches(mixed)));
    for (final raw in rawAmounts) {
      expect(text, isNot(contains(raw)), reason: '"$text" shows $raw');
    }
  }
}

SwapStatusDetailRowData _detailRow(
  List<SwapStatusDetailRowData> rows,
  String label,
) {
  return rows.singleWhere((row) => row.label == label);
}

AddressBookContact _contact({
  required String label,
  required AddressBookNetwork network,
  required String address,
}) {
  return AddressBookContact(
    id: 'contact_$label',
    label: label,
    network: network,
    address: address,
    profilePictureId: 'pfp-01',
    createdAtMs: 0,
    updatedAtMs: 0,
  );
}
