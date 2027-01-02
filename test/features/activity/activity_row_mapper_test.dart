import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zcash_wallet/src/core/layout/app_form_factor.dart';
import 'package:zcash_wallet/src/core/theme/app_theme.dart';
import 'package:zcash_wallet/src/core/widgets/app_icon.dart';
import 'package:zcash_wallet/src/features/activity/activity_amount_text.dart';
import 'package:zcash_wallet/src/features/activity/activity_row_mapper.dart';
import 'package:zcash_wallet/src/features/activity/consolidation_activity.dart';
import 'package:zcash_wallet/src/core/zcash/spendable_wait.dart';
import 'package:zcash_wallet/src/features/activity/gift_card_activity_index.dart';
import 'package:zcash_wallet/src/features/activity/models/activity_row_data.dart';
import 'package:zcash_wallet/src/features/activity/transaction_completeness.dart';
import 'package:zcash_wallet/src/features/activity/widgets/activity_feed.dart';
import 'package:zcash_wallet/src/rust/api/sync.dart' as rust_sync;

import '../../fixtures/private_shielding_activity.dart';
import '../../support/localized_test_scope.dart';
import '../../support/test_l10n.dart';
import 'package:zcash_wallet/src/providers/pending_activity_evidence_provider.dart';

/// The estimate whose English text is [label], or null for fallback copy.
ActivityEta? _etaFor(String? label) =>
    {for (final eta in ActivityEta.values) eta.label(testL10n): eta}[label];

void main() {
  Future<ActivityRowData> mapRow(
    WidgetTester tester,
    rust_sync.TransactionInfo transaction, {
    GiftCardActivityKind? giftCardKind,
    BigInt? giftCardAmountZatoshi,
    int? giftCardBatchCount,
    bool giftCardClaimInFlight = false,
    bool privateQueriesEnabled = false,
    bool privateCheckNoticeShown = false,
    String? giftCardDisplayPool,
    String? pendingLabel,
    bool showPendingEstimate = true,
    bool hidden = false,
    ConsolidationActivity consolidation = const ConsolidationActivity(),
  }) async {
    late ActivityRowData row;
    await tester.pumpWidget(
      AppTheme(
        data: AppThemeData.light,
        child: LocalizedTestScope(
          child: Builder(
            builder: (context) {
              row = buildTransactionActivityRow(
                context: context,
                transaction: transaction,
                privateQueriesEnabled: privateQueriesEnabled,
                privateCheckNoticeShown: privateCheckNoticeShown,
                pendingEta: _etaFor(pendingLabel),
                pendingFallbackLabel: _etaFor(pendingLabel) == null
                    ? pendingLabel
                    : null,
                showPendingEstimate: showPendingEstimate,
                privacyModeEnabled: hidden,
                consolidation: consolidation,
                giftCardKind: giftCardKind,
                giftCardAmountZatoshi: giftCardAmountZatoshi,
                giftCardBatchCount: giftCardBatchCount,
                giftCardClaimInFlight: giftCardClaimInFlight,
                giftCardDisplayPool: giftCardDisplayPool,
              );
              return const SizedBox.shrink();
            },
          ),
        ),
      ),
    );
    return row;
  }

  testWidgets('only confirmed hybrid payments get a tag next to Shielded', (
    tester,
  ) async {
    for (final kind in ['sent', 'received']) {
      for (final hybrid in [true, false, null]) {
        final row = await mapRow(
          tester,
          _transaction(
            txKind: kind,
            displayPool: 'ironwood',
            hybridEncryption: hybrid,
            discoveredByPir: true,
          ),
        );
        expect(row.subtitle, 'Shielded');
        expect(row.hybridEncryption, hybrid == true);
        expect(row.discoveredByPir, hybrid == true && kind == 'received');
      }
    }
  });

  testWidgets(
    'estimates and long waits use an hourglass; fallback copy has no icon',
    (tester) async {
      final tx = _transaction(txKind: 'sent', minedHeight: BigInt.zero);
      for (final label in [
        'Est. 1–3 min',
        'Est. 2–6 min',
        'Taking longer',
        'Checking status',
        'Waiting for connection',
      ]) {
        final row = await mapRow(tester, tx, pendingLabel: label);
        expect(row.subtitle, label);
        expect(
          row.subtitleIconName,
          label.startsWith('Est.') || label == 'Taking longer'
              ? AppIcons.time
              : isNull,
        );
        expect(row.leadingIconName, AppIcons.loader);
      }
    },
  );

  testWidgets('pending ETA replaces only the pool subtitle and its icon', (
    tester,
  ) async {
    for (final kind in ['sent', 'received', 'receiving']) {
      final pending = _transaction(txKind: kind, minedHeight: BigInt.zero);
      final row = await mapRow(tester, pending, pendingLabel: 'Est. 1–3 min');
      expect(row.subtitle, 'Est. 1–3 min');
      expect(row.subtitleIconName, AppIcons.time);
      expect(row.timestampText, (await mapRow(tester, pending)).timestampText);
      expect((await mapRow(tester, pending)).subtitle, 'Checking status');
      expect(
        (await mapRow(
          tester,
          _transaction(txKind: kind),
          pendingLabel: 'Est. 1–3 min',
        )).subtitle,
        'Shielded',
      );
      expect(
        (await mapRow(
          tester,
          _transaction(
            txKind: kind,
            minedHeight: BigInt.zero,
            expiredUnmined: true,
          ),
          pendingLabel: 'Est. 1–3 min',
        )).subtitle,
        'Shielded',
      );
    }
    for (final giftKind in GiftCardActivityKind.values) {
      final row = await mapRow(
        tester,
        _transaction(
          txKind: giftKind == GiftCardActivityKind.created
              ? 'sent'
              : 'receiving',
          minedHeight: BigInt.zero,
        ),
        giftCardKind: giftKind,
        pendingLabel: 'Est. 1–3 min',
      );
      expect(row.subtitle, 'Est. 1–3 min');
      expect(row.subtitleIconName, AppIcons.time);
    }
    expect(
      (await mapRow(
        tester,
        _transaction(txKind: 'migration', minedHeight: BigInt.zero),
        pendingLabel: 'Est. 1–3 min',
      )).subtitle,
      'Orchard → Ironwood',
    );
    expect(
      (await mapRow(
        tester,
        _transaction(txKind: 'shielded', minedHeight: BigInt.zero),
        pendingLabel: 'Est. 1–3 min',
      )).subtitle,
      'Est. 1–3 min',
    );
  });

  testWidgets(
    'shielding progresses until mined and keeps its unsigned amount',
    (tester) async {
      final pending = _transaction(
        txKind: 'shielded',
        minedHeight: BigInt.zero,
      );
      for (final label in [
        null,
        'Est. 1–3 min',
        'Taking longer',
        'Checking status',
        'Waiting for connection',
      ]) {
        final row = await mapRow(tester, pending, pendingLabel: label);
        expect(row.title, _pendingTitle('Shielding'));
        expect(row.leadingIconName, AppIcons.loader);
        expect(row.subtitle, label ?? 'Checking status');
        expect(
          row.subtitleIconName,
          label == 'Est. 1–3 min' || label == 'Taking longer'
              ? AppIcons.time
              : isNull,
        );
        expect(row.amountText, isNot(startsWith('+')));
        expect(row.amountText, isNot(startsWith('-')));
      }
      final hiddenEstimate = await mapRow(
        tester,
        pending,
        pendingLabel: 'Est. 1–3 min',
        showPendingEstimate: false,
      );
      expect(hiddenEstimate.leadingIconName, AppIcons.loader);
      expect(hiddenEstimate.subtitle, isNull);

      for (final expired in [false, true]) {
        final row = await mapRow(
          tester,
          _transaction(
            txKind: 'shielded',
            minedHeight: expired ? BigInt.zero : BigInt.from(100),
            expiredUnmined: expired,
          ),
          pendingLabel: 'Est. 1–3 min',
        );
        expect(row.title, 'Shielded');
        expect(row.leadingIconName, AppIcons.shieldKeyhole);
        expect(row.subtitle, isNull);
        expect(row.statusText, expired ? 'Failed' : 'Completed');
      }
    },
  );

  testWidgets('ordinary sends and receipts label the exact output pool', (
    tester,
  ) async {
    for (final kind in ['sent', 'received']) {
      for (final (pool, label, icon) in [
        ('ironwood', 'Shielded', AppIcons.shieldKeyhole),
        ('orchard', 'Orchard', AppIcons.shieldKeyhole),
        ('sapling', 'Sapling', AppIcons.shieldKeyhole),
        ('transparent', 'Transparent', AppIcons.transparentBalance),
        ('mixed', 'Mixed', null),
        ('unknown', null, null),
      ]) {
        final row = await mapRow(
          tester,
          _transaction(
            txKind: kind,
            activityPool: pool,
            minedHeight: kind == 'receiving' ? BigInt.zero : null,
          ),
        );
        expect(row.subtitle, label, reason: '$kind/$pool');
        expect(row.subtitleIconName, icon, reason: '$kind/$pool');
      }
    }
  });

  testWidgets('gift cards use exact activity and persisted destination pools', (
    tester,
  ) async {
    for (final kind in GiftCardActivityKind.values) {
      for (final (legacyPool, activityPool, label) in [
        ('ironwood', 'ironwood', 'Shielded'),
        ('shielded', 'orchard', 'Orchard'),
        ('shielded', 'sapling', 'Sapling'),
        ('shielded', 'mixed', 'Mixed'),
        ('transparent', 'transparent', 'Transparent'),
        ('shielded', null, 'Shielded'),
      ]) {
        final transaction = _transaction(
          txKind: kind == GiftCardActivityKind.created ? 'sent' : 'received',
          displayPool: legacyPool,
          activityPool: activityPool,
        );
        final row = await mapRow(tester, transaction, giftCardKind: kind);
        expect(row.subtitle, label);
        expect(
          row.subtitleIconName,
          label == 'Mixed'
              ? isNull
              : label == 'Transparent'
              ? AppIcons.transparentBalance
              : AppIcons.shieldKeyhole,
        );
        for (final (pool, expected) in [
          ('ironwood', 'Shielded'),
          ('orchard', 'Orchard'),
          ('sapling', 'Sapling'),
        ]) {
          final overridden = await mapRow(
            tester,
            transaction,
            giftCardKind: kind,
            giftCardDisplayPool: pool,
          );
          expect(overridden.subtitle, expected);
          expect(overridden.subtitleIconName, AppIcons.shieldKeyhole);
        }
        final pending = await mapRow(
          tester,
          _transaction(
            txKind: kind == GiftCardActivityKind.created ? 'sent' : 'received',
            minedHeight: BigInt.zero,
            activityPool: activityPool,
          ),
          giftCardKind: kind,
          giftCardDisplayPool: 'ironwood',
          pendingLabel: 'Est. 1–3 min',
        );
        expect(pending.subtitle, 'Est. 1–3 min');
        expect(pending.subtitleIconName, AppIcons.time);
      }
    }
  });

  testWidgets('missing activity pool retains legacy fallback labels', (
    tester,
  ) async {
    final ironwood = await mapRow(
      tester,
      _transaction(txKind: 'sent', displayPool: 'ironwood'),
    );
    expect(ironwood.subtitle, 'Shielded');
    final legacy = await mapRow(tester, _transaction(txKind: 'received'));
    expect(legacy.subtitle, 'Shielded');
  });

  testWidgets('private Enhance shape keeps an incomplete debit neutral', (
    tester,
  ) async {
    final transaction = loadPrivateTransparentActivity();
    final row = await mapRow(tester, transaction, privateQueriesEnabled: true);
    expect(row.title, testL10n.activityReceiptNetChange);
    expect(row.subtitle, isNull);
    expect(row.subtitleIconName, isNull);
    expect(row.amountText, '-0.00215 ZEC');
    expect(row.statusText, 'Completed');
    expect(row.amountSubtitle, testL10n.activityReceiptDetailsIncomplete);
    expect(transaction.displayPool, 'unknown');
    expect(transaction.provisional, isTrue);
    expect(transaction.detailsComplete, isFalse);
    expect(transaction.feeState, rust_sync.TransactionFeeState.unknown);
    expect(transaction.fee, BigInt.zero);
  });

  testWidgets(
    'a mined gift claim stays in progress until card reconciliation completes',
    (tester) async {
      final tx = _transaction(txKind: 'received');
      final pending = await mapRow(
        tester,
        tx,
        giftCardKind: GiftCardActivityKind.redeemed,
        giftCardClaimInFlight: true,
      );
      expect(pending.title, _pendingTitle('Redeeming a card'));
      expect(pending.statusText, 'In progress');
      expect(pending.leadingIconName, AppIcons.loader);
      final completed = await mapRow(
        tester,
        tx,
        giftCardKind: GiftCardActivityKind.redeemed,
      );
      expect(completed.title, 'Redeemed a gift card');
      expect(completed.statusText, 'Completed');
      expect(completed.stableId, pending.stableId);
      final regular = await mapRow(tester, tx);
      expect(regular.title, 'Received');
    },
  );

  testWidgets('an expired visible leg does not fail an in-flight card', (
    tester,
  ) async {
    final tx = _transaction(
      txKind: 'receiving',
      minedHeight: BigInt.zero,
      expiredUnmined: true,
    );
    final row = await mapRow(
      tester,
      tx,
      giftCardKind: GiftCardActivityKind.redeemed,
      giftCardClaimInFlight: true,
    );
    expect(row.title, _pendingTitle('Redeeming a card'));
    expect(row.statusText, 'In progress');
    expect(row.amountSubtitle, isNot('Refunded'));
    final ordinary = await mapRow(tester, tx);
    expect(ordinary.statusText, 'Failed');
    final failedCard = await mapRow(
      tester,
      tx,
      giftCardKind: GiftCardActivityKind.redeemed,
    );
    expect(failedCard.statusText, 'Failed');
  });

  testWidgets('unconfirmed send renders as an in-flight loader row', (
    tester,
  ) async {
    final row = await mapRow(
      tester,
      _transaction(txKind: 'sent', minedHeight: BigInt.zero),
    );
    expect(row.title, _pendingTitle('Sending'));
    expect(row.leadingIconName, AppIcons.loader);
    expect(row.statusText, 'In progress');
  });

  testWidgets('transaction rows expose a stable identity', (tester) async {
    final row = await mapRow(tester, _transaction(txKind: 'sent'));

    expect(row.stableId, 'tx:ab12cd34:sent');
  });

  testWidgets('receive rows keep identity when pending rows are mined', (
    tester,
  ) async {
    final pending = await mapRow(
      tester,
      _transaction(txKind: 'receiving', minedHeight: BigInt.zero),
    );
    final confirmed = await mapRow(tester, _transaction(txKind: 'received'));

    expect(pending.stableId, 'tx:ab12cd34:received');
    expect(confirmed.stableId, pending.stableId);
  });

  testWidgets('unconfirmed receive renders as an in-flight loader row', (
    tester,
  ) async {
    final row = await mapRow(
      tester,
      _transaction(txKind: 'receiving', minedHeight: BigInt.zero),
    );
    expect(row.title, _pendingTitle('Receiving'));
    expect(row.leadingIconName, AppIcons.loader);
  });

  testWidgets('mined transactions keep their settled titles, icons and pools', (
    tester,
  ) async {
    final sent = await mapRow(tester, _transaction(txKind: 'sent'));
    expect(sent.title, 'Sent');
    expect(sent.leadingIconName, AppIcons.plane);

    for (final height in [1000, 990]) {
      final received = await mapRow(
        tester,
        _transaction(txKind: 'received', minedHeight: BigInt.from(height)),
      );
      expect(received.title, 'Received');
      expect(received.leadingIconName, AppIcons.arrowDownCircle);
      expect(received.subtitle, 'Shielded');
      expect(received.subtitleIconName, AppIcons.shieldKeyhole);
    }
  });

  testWidgets('Gift Card transactions use their Figma titles and icon', (
    tester,
  ) async {
    final created = await mapRow(
      tester,
      _transaction(txKind: 'sent'),
      giftCardKind: GiftCardActivityKind.created,
      giftCardAmountZatoshi: BigInt.from(100000),
    );
    final redeemed = await mapRow(
      tester,
      _transaction(txKind: 'received'),
      giftCardKind: GiftCardActivityKind.redeemed,
      giftCardAmountZatoshi: BigInt.from(100000),
    );

    expect(created.title, 'Created a gift card');
    expect(created.leadingIconName, AppIcons.giftCard);
    expect(created.subtitle, 'Shielded');
    expect(created.amountText, '-0.001 ZEC');
    expect(redeemed.title, 'Redeemed a gift card');
    expect(redeemed.leadingIconName, AppIcons.giftCard);
    expect(redeemed.amountText, '+0.001 ZEC');
  });

  testWidgets('created batch has one row with its full card value', (
    tester,
  ) async {
    final row = await mapRow(
      tester,
      _transaction(txKind: 'sent'),
      giftCardKind: GiftCardActivityKind.created,
      giftCardBatchCount: 20,
      giftCardAmountZatoshi: BigInt.from(200000000),
    );
    expect(row.title, 'Created 20 gift cards');
    expect(row.amountText, '-2 ZEC');
    expect(row.leadingIconName, AppIcons.giftCard);
    expect(
      giftCardActivityTitle(
        testL10n,
        GiftCardActivityKind.created,
        isInFlight: true,
        isFailed: false,
        batchCount: 20,
      ),
      _pendingTitle('Creating 20 cards'),
    );
    expect(
      giftCardActivityTitle(
        testL10n,
        GiftCardActivityKind.created,
        isInFlight: false,
        isFailed: true,
        batchCount: 20,
      ),
      'Gift card group failed',
    );
  });

  for (final (kind, pool, title, direction) in [
    (
      'vault_deposit',
      'ironwood',
      'Deposited to vault',
      'Shielded → Post-quantum',
    ),
    (
      'vault_deposit',
      'transparent',
      'Deposited to vault',
      'Transparent → Post-quantum',
    ),
    (
      'vault_deposit',
      'sapling',
      'Deposited to vault',
      'Sapling → Post-quantum',
    ),
    (
      'vault_withdrawal',
      'ironwood',
      'Withdrawn from vault',
      'Post-quantum → Shielded',
    ),
    (
      'vault_withdrawal',
      'transparent',
      'Withdrawn from vault',
      'Post-quantum → Transparent',
    ),
  ]) {
    testWidgets('vault activity: $direction', (tester) async {
      final deposit = kind == 'vault_deposit';
      rust_sync.TransactionInfo transfer({
        bool pending = false,
        bool expired = false,
      }) => _transaction(
        txKind: kind,
        activityPool: pool,
        displayPool: deposit ? 'quantum_safe' : pool,
        minedHeight: pending || expired ? BigInt.zero : null,
        expiredUnmined: expired,
        fee: BigInt.from(10000),
        accountBalanceDelta: -10000,
      );
      final row = await mapRow(tester, transfer());
      expect(row.title, title);
      expect(row.subtitle, direction);
      expect(row.labelMaxLines, 2);
      expect(row.leadingIconName, AppIcons.postQuantum);
      expect(row.amountText, '120 ZEC');
      final pending = await mapRow(
        tester,
        transfer(pending: true),
        pendingLabel: 'Checking',
      );
      expect(
        pending.title,
        deposit ? 'Depositing to vault...' : 'Withdrawing from vault...',
      );
      expect(pending.leadingIconName, AppIcons.loader);
      expect(pending.subtitle, 'Checking');
      final failed = await mapRow(tester, transfer(expired: true));
      expect(failed.title, deposit ? 'Deposit failed' : 'Withdrawal failed');
      expect(failed.statusText, 'Failed');
      expect(failed.subtitle, direction);
    });
  }

  testWidgets('a PQ payment stays a payment regardless of its pool', (
    tester,
  ) async {
    for (final kind in ['sent', 'received']) {
      final row = await mapRow(
        tester,
        _transaction(txKind: kind, displayPool: 'quantum_safe'),
      );
      expect(row.title, kind == 'sent' ? 'Sent' : 'Received');
      expect(row.subtitle, 'Post-quantum');
    }
  });

  testWidgets(
    'consolidation shows the unsigned output and time unless expired',
    (tester) async {
      for (final (mined, expired, title) in [
        (true, false, 'Notes consolidated'),
        (false, false, _pendingTitle('Consolidating notes')),
        (false, true, 'Consolidation failed'),
      ]) {
        final row = await mapRow(
          tester,
          _transaction(
            txKind: 'consolidation',
            fee: BigInt.from(16000),
            minedHeight: mined ? BigInt.one : BigInt.zero,
            expiredUnmined: expired,
          ),
        );
        expect(row.title, title);
        expect(row.amountText, expired ? '--' : '120 ZEC');
        expect(row.amountSubtitle, isNull);
        expect(row.statusIsRoutine, !expired);
        if (expired) expect(row.statusText, 'Failed');
        expect(row.timestampText, isNotEmpty);
        expect(
          row.subtitle,
          expired
              ? null
              : mined
              ? '16 notes combined'
              : '0 of 2 confirmations',
        );
        expect(
          row.leadingIconName,
          mined || expired ? AppIcons.consolidation : AppIcons.loader,
        );
      }
    },
  );

  testWidgets(
    'consolidation keeps the output amount while waiting or submission is unknown',
    (tester) async {
      final tx = _transaction(txKind: 'consolidation', fee: BigInt.from(16000));
      final waiting = await mapRow(
        tester,
        tx,
        consolidation: const ConsolidationActivity(
          wait: (
            confirmations: 1,
            requiredConfirmations: 2,
            wait: AvailableIn.underMinute(),
          ),
        ),
      );
      expect(waiting.subtitle, '1 of 2 confirmations');
      expect(waiting.title, _pendingTitle('Consolidating notes'));
      expect(waiting.amountText, '120 ZEC');
      expect(waiting.amountSubtitle, isNull);
      expect(waiting.statusIsRoutine, isTrue);
      final noFee = await mapRow(tester, _transaction(txKind: 'consolidation'));
      expect(noFee.amountText, '120 ZEC');
      expect(noFee.amountSubtitle, isNull);
      final uncertain = await mapRow(
        tester,
        _transaction(
          txKind: 'consolidation',
          fee: BigInt.from(16000),
          minedHeight: BigInt.zero,
        ),
        consolidation: const ConsolidationActivity(unknown: true),
      );
      expect(uncertain.title, 'Submission unknown');
      expect(uncertain.subtitle, 'Check status before retrying');
      expect(uncertain.amountText, '120 ZEC');
      expect(uncertain.amountSubtitle, isNull);
      expect(uncertain.statusIsRoutine, isTrue);
    },
  );

  testWidgets(
    'consolidation keeps the timestamp and masks the amount in text and semantics',
    (tester) async {
      final tx = _transaction(
        txKind: 'consolidation',
        displayAmount: BigInt.from(105000000),
        fee: BigInt.from(80000),
      );
      for (final hidden in [false, true]) {
        final row = await mapRow(tester, tx, hidden: hidden);
        await tester.pumpWidget(
          AppTheme(
            data: AppThemeData.light,
            child: LocalizedTestScope(
              child: Center(child: ActivityFeedRow(row: row)),
            ),
          ),
        );
        expect(find.text(row.timestampText), findsOneWidget);
        expect(find.text('1.05 ZEC'), hidden ? findsNothing : findsOneWidget);
        expect(
          find.bySemanticsLabel(RegExp(r'1\.05 ZEC')),
          hidden ? findsNothing : findsWidgets,
        );
        expect(find.text('0.0008 ZEC'), findsNothing);
        expect(find.text('Network fee'), findsNothing);
        if (hidden) expect(find.text('••• ZEC'), findsOneWidget);
      }
    },
  );

  for (final (source, title, subtitle) in [
    ('orchard', 'Migrated to Ironwood', 'Orchard → Ironwood'),
    ('sapling', 'Migrated to Ironwood', 'Sapling → Ironwood'),
    ('old_keys', 'Migrated to new keys', 'Old keys → New keys'),
  ]) {
    testWidgets('a confirmed $source migration names where funds went', (
      tester,
    ) async {
      final row = await mapRow(
        tester,
        _transaction(
          txKind: 'migration',
          displayPool: 'ironwood',
          migrationSourcePool: source,
        ),
      );

      expect(row.title, title);
      expect(row.subtitle, subtitle);
      expect(row.leadingIconName, AppIcons.migrationFast);
      expect(row.amountText, '120 ZEC');
    });
  }

  testWidgets('unconfirmed migration renders as an in-flight activity row', (
    tester,
  ) async {
    final row = await mapRow(
      tester,
      _transaction(
        txKind: 'migration',
        minedHeight: BigInt.zero,
        displayPool: 'ironwood',
      ),
    );

    expect(row.title, _pendingTitle('Migrating to Ironwood'));
    expect(row.leadingIconName, AppIcons.loader);
    expect(row.statusText, 'In progress');
  });

  testWidgets('expired send stays a failed row, not an in-flight one', (
    tester,
  ) async {
    final row = await mapRow(
      tester,
      _transaction(
        txKind: 'sent',
        minedHeight: BigInt.zero,
        expiredUnmined: true,
      ),
    );
    expect(row.title, 'Send failed');
    expect(row.leadingIconName, isNot(AppIcons.loader));
  });

  testWidgets('zero-value sends and receipts show 0 ZEC', (tester) async {
    for (final kind in ['sent', 'received', 'receiving']) {
      final row = await mapRow(
        tester,
        _transaction(txKind: kind, displayAmount: BigInt.zero),
      );
      expect(
        row.amountText,
        activityAmountTextForFormFactor('0 ZEC'),
        reason: kind,
      );
    }

    final failedSend = await mapRow(
      tester,
      _transaction(
        txKind: 'sent',
        minedHeight: BigInt.zero,
        expiredUnmined: true,
        displayAmount: BigInt.zero,
      ),
    );
    expect(failedSend.title, 'Send failed');
    expect(failedSend.amountSubtitle, isNull);

    final unknown = await mapRow(
      tester,
      _transaction(txKind: 'unknown', displayAmount: BigInt.zero),
    );
    expect(unknown.amountText, activityAmountTextForFormFactor('--'));
  });

  testWidgets('transaction rows route the amount through the form-factor gate', (
    tester,
  ) async {
    final row = await mapRow(
      tester,
      _transaction(txKind: 'sent', displayAmount: BigInt.from(1234567890000)),
    );

    // Lane-agnostic: desktop keeps the full amount, mobile compacts it. Both
    // are exactly what activityAmountTextForFormFactor yields for this raw text.
    expect(row.amountText, activityAmountTextForFormFactor('-12345.6789 ZEC'));
  });

  testWidgets('only uncertain activity summaries are marked incomplete', (
    tester,
  ) async {
    final complete = await mapRow(tester, _transaction(txKind: 'sent'));
    expect(complete.amountSubtitle, isNull);

    final provisional = await mapRow(
      tester,
      _transaction(
        txKind: 'sent',
        displayPool: 'unknown',
        detailsComplete: false,
        provisional: true,
      ),
      privateQueriesEnabled: true,
    );
    expect(
      provisional.amountSubtitle,
      testL10n.activityReceiptDetailsIncomplete,
    );

    final undiscoveredSelfReceipt = await mapRow(
      tester,
      _transaction(txKind: 'sent', provisional: true),
      privateQueriesEnabled: true,
    );
    expect(
      undiscoveredSelfReceipt.amountSubtitle,
      testL10n.activityReceiptDetailsIncomplete,
    );

    // A receive with every effect known can still lack a memo.
    final missingDetails = await mapRow(
      tester,
      _transaction(txKind: 'received', detailsComplete: false),
      privateQueriesEnabled: true,
    );
    expect(missingDetails.amountSubtitle, isNull);

    final publicIncomplete = await mapRow(
      tester,
      _transaction(txKind: 'sent', detailsComplete: false, provisional: true),
    );
    expect(publicIncomplete.amountSubtitle, isNull);
  });

  testWidgets('a row awaiting the private check says so', (tester) async {
    final waiting = _transaction(
      txKind: 'received',
      provisional: true,
      awaitsPrivateCheck: true,
    );
    final checking = await mapRow(tester, waiting, privateQueriesEnabled: true);
    expect(checking.amountSubtitle, testL10n.activityRowCheckingPrivately);

    // An expired entry is never mined into coverage.
    final expired = await mapRow(
      tester,
      _transaction(
        txKind: 'received',
        provisional: true,
        awaitsPrivateCheck: true,
        expiredUnmined: true,
      ),
      privateQueriesEnabled: true,
    );
    expect(
      expired.amountSubtitle,
      isNot(testL10n.activityRowCheckingPrivately),
    );

    // A send the wallet just built waits on scanning, not the check, and the
    // wallet does not report it as waiting on the check.
    final justSent = await mapRow(
      tester,
      _transaction(txKind: 'sent', provisional: true, minedHeight: BigInt.zero),
      privateQueriesEnabled: true,
    );
    expect(justSent.amountSubtitle, testL10n.activityReceiptDetailsIncomplete);
  });

  testWidgets('a list notice replaces the label on provisional rows only', (
    tester,
  ) async {
    final waiting = await mapRow(
      tester,
      _transaction(
        txKind: 'received',
        provisional: true,
        awaitsPrivateCheck: true,
      ),
      privateQueriesEnabled: true,
      privateCheckNoticeShown: true,
    );
    expect(waiting.amountSubtitle, isNull);

    // The list covers the summary; missing payment details stay with the
    // receipt, which still says Incomplete.
    final waitingWithoutMemo = await mapRow(
      tester,
      _transaction(
        txKind: 'received',
        provisional: true,
        awaitsPrivateCheck: true,
        detailsComplete: false,
      ),
      privateQueriesEnabled: true,
      privateCheckNoticeShown: true,
    );
    expect(waitingWithoutMemo.amountSubtitle, isNull);

    // An unknown role or pool is not the private check's to resolve.
    final unknownPool = await mapRow(
      tester,
      _transaction(txKind: 'sent', displayPool: 'unknown'),
      privateQueriesEnabled: true,
      privateCheckNoticeShown: true,
    );
    expect(
      unknownPool.amountSubtitle,
      testL10n.activityReceiptDetailsIncomplete,
    );
  });

  testWidgets('a recovered exact send keeps the public activity summary', (
    tester,
  ) async {
    final transaction = _transaction(
      txKind: 'sent',
      displayPool: 'transparent',
      detailsComplete: false,
      displayAmount: BigInt.from(10000),
      fee: BigInt.from(10000),
      accountBalanceDelta: -20000,
    );
    final privateRow = await mapRow(
      tester,
      transaction,
      privateQueriesEnabled: true,
    );
    final publicRow = await mapRow(tester, transaction);

    expect(privateRow.title, 'Sent');
    expect(privateRow.subtitle, 'Transparent');
    expect(
      privateRow.amountText,
      activityAmountTextForFormFactor('-0.0001 ZEC'),
    );
    expect(privateRow.amountSubtitle, isNull);
    expect(privateRow.timestampText, publicRow.timestampText);
    expect(privateRow.timestampText, isNotEmpty);
    expect(
      transactionDetailsIncomplete(transaction),
      isTrue,
      reason: 'the expanded receipt still lacks recipient details',
    );
  });

  testWidgets(
    'settled mixed recovery rows keep dates and incomplete receipts',
    (tester) async {
      for (final example in [
        ('sent', 250000, '-0.0025 ZEC'),
        ('received', 250000, '+0.0025 ZEC'),
        ('sent', 200000, '-0.002 ZEC'),
      ]) {
        final transaction = _transaction(
          txKind: example.$1,
          displayPool: 'transparent',
          activityPool: 'transparent',
          displayAmount: BigInt.from(example.$2),
          detailsComplete: false,
          provisional: false,
        );
        final row = await mapRow(
          tester,
          transaction,
          privateQueriesEnabled: true,
        );
        expect(row.amountText, activityAmountTextForFormFactor(example.$3));
        expect(row.amountSubtitle, isNull);
        expect(
          row.timestampText,
          (await mapRow(tester, transaction)).timestampText,
        );
        expect(row.timestampText, isNotEmpty);
        expect(transactionDetailsIncomplete(transaction), isTrue);
      }
    },
  );

  testWidgets('a settled movement with an unknown role or pool stays marked', (
    tester,
  ) async {
    for (final transaction in [
      _transaction(txKind: 'unknown', detailsComplete: false),
      _transaction(
        txKind: 'sent',
        displayPool: 'unknown',
        activityPool: 'transparent',
        detailsComplete: false,
        amountIncludesFee: true,
      ),
    ]) {
      final row = await mapRow(
        tester,
        transaction,
        privateQueriesEnabled: true,
      );
      expect(row.amountSubtitle, testL10n.activityReceiptDetailsIncomplete);
    }
  });

  testWidgets('fee-sized net changes keep their incomplete sent row', (
    tester,
  ) async {
    rust_sync.TransactionInfo recovered({
      required int displayAmount,
      required int fee,
      bool amountIncludesFee = true,
    }) => _transaction(
      txKind: 'sent',
      displayPool: 'unknown',
      detailsComplete: false,
      provisional: true,
      displayAmount: BigInt.from(displayAmount),
      fee: BigInt.from(fee),
      amountIncludesFee: amountIncludesFee,
      accountBalanceDelta: -displayAmount,
    );

    // A provisional mixed-pool debit cannot establish a fee-only activity.
    final movement = await mapRow(
      tester,
      recovered(displayAmount: 20000, fee: 20000),
      privateQueriesEnabled: true,
    );
    expect(movement.title, testL10n.activityReceiptNetChange);
    expect(movement.amountText, activityAmountTextForFormFactor('-0.0002 ZEC'));
    expect(movement.amountSubtitle, testL10n.activityReceiptDetailsIncomplete);

    // A net change keeps its sent row and its whole amount: a row has no fee
    // line to repeat the fee in.
    final netChange = await mapRow(
      tester,
      recovered(displayAmount: 70000000, fee: 10000),
    );
    expect(netChange.title, testL10n.activityReceiptNetChange);
    expect(netChange.amountText, activityAmountTextForFormFactor('-0.7 ZEC'));

    final payment = await mapRow(
      tester,
      recovered(displayAmount: 65000, fee: 65000, amountIncludesFee: false),
    );
    expect(payment.title, 'Sent', reason: 'a payment equal to its fee');
  });

  testWidgets('established self-transfer reads as its network fee', (
    tester,
  ) async {
    // A recovered self-transfer keeps its transparent pool in the entry, but
    // a fee shows no pool.
    final selfTransfer = await mapRow(
      tester,
      _transaction(
        txKind: 'sent',
        displayPool: 'transparent',
        accountBalanceDelta: -10000,
        detailsComplete: false,
        displayAmount: BigInt.from(10000),
        fee: BigInt.from(10000),
        amountIncludesFee: true,
      ),
    );
    expect(selfTransfer.title, testL10n.activityReceiptNetChange);
    expect(
      selfTransfer.amountText,
      activityAmountTextForFormFactor('-0.0001 ZEC'),
    );
    expect(selfTransfer.subtitle, isNull);
    expect(selfTransfer.subtitleIconName, isNull);
  });

  testWidgets(
    'a privately recovered shielding is a complete Shielded row, not a Sent',
    (tester) async {
      final cases = loadPrivateShieldingCases(
        txidHex: 'ab12cd34',
        minedHeight: BigInt.from(3498120),
        blockTime: BigInt.from(1790520240),
      );
      final expected = ['0.0018 ZEC', '0.004 ZEC'];
      expect(cases, hasLength(expected.length));
      for (final (index, shielding) in cases.indexed) {
        final row = await mapRow(
          tester,
          shielding.transaction,
          privateQueriesEnabled: true,
        );
        expect(row.title, 'Shielded');
        expect(row.leadingIconName, AppIcons.shieldKeyhole);
        expect(
          row.amountText,
          activityAmountTextForFormFactor(expected[index]),
        );
        expect(row.amountSubtitle, isNull, reason: 'details are complete');
      }
    },
  );

  testWidgets('a failed entry keeps its refund note', (tester) async {
    final row = await mapRow(
      tester,
      _transaction(
        txKind: 'sent',
        minedHeight: BigInt.zero,
        expiredUnmined: true,
        provisional: true,
      ),
    );
    expect(row.amountSubtitle, 'Refunded');
  });
}

rust_sync.TransactionInfo _transaction({
  bool? hybridEncryption,
  bool? discoveredByPir,
  required String txKind,
  BigInt? minedHeight,
  bool expiredUnmined = false,
  BigInt? displayAmount,
  String displayPool = 'shielded',
  bool detailsComplete = true,
  bool provisional = false,
  bool awaitsPrivateCheck = false,
  String? activityPool,
  String? migrationSourcePool,
  BigInt? fee,
  bool amountIncludesFee = false,
  int accountBalanceDelta = 0,
}) {
  return rust_sync.TransactionInfo(
    hybridEncryption: hybridEncryption,
    discoveredByPir: discoveredByPir,
    txidHex: 'ab12cd34',
    minedHeight: minedHeight ?? BigInt.from(2500000),
    expiredUnmined: expiredUnmined,
    accountBalanceDelta: accountBalanceDelta,
    fee: fee ?? BigInt.zero,
    feeState: fee == null
        ? rust_sync.TransactionFeeState.notApplicable
        : rust_sync.TransactionFeeState.known,
    detailsComplete: detailsComplete,
    provisional: provisional,
    awaitsPrivateCheck: awaitsPrivateCheck,
    amountIncludesFee: amountIncludesFee,
    blockTime: BigInt.from(1750000000),
    isTransparent: displayPool == 'transparent',
    txKind: txKind,
    consolidationInputCount: txKind == 'consolidation' ? 16 : null,
    displayAmount: displayAmount ?? BigInt.from(12000000000),
    displayPool: displayPool,
    activityPool: activityPool,
    migrationSourcePool: migrationSourcePool,
    createdTime: BigInt.from(1750000000),
  );
}

/// Mobile drops the space before a pending title's ellipsis.
String _pendingTitle(String verb) =>
    kAppFormFactor == AppFormFactor.mobile ? '$verb...' : '$verb ...';
