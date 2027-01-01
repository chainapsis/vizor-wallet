import 'dart:async';
import 'package:zcash_wallet/src/core/config/swap_feature_config.dart';
import 'package:zcash_wallet/src/app_bootstrap.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zcash_wallet/src/features/activity/activity_eta_provider.dart';
import 'package:zcash_wallet/src/providers/account_provider.dart';
import 'package:zcash_wallet/src/providers/pending_activity_evidence_provider.dart';
import 'package:zcash_wallet/src/providers/sync_provider.dart';
import 'package:zcash_wallet/src/providers/sync_failure.dart';

import '../fakes/fake_sync_notifier.dart';
import 'package:zcash_wallet/src/features/activity/gift_card_activity_index.dart';
import 'package:zcash_wallet/src/features/swap/providers/swap_activity_store.dart';
import 'package:zcash_wallet/src/rust/api/sync.dart' as rust_sync;
import 'package:zcash_wallet/src/features/payment_links/models/vizor_payment_link.dart';
import 'package:zcash_wallet/src/features/payment_links/services/payment_link_received_store.dart';
import 'package:zcash_wallet/src/features/swap/models/swap_models.dart';

class _Accounts extends AccountNotifier {
  @override
  Future<AccountState> build() async =>
      const AccountState(activeAccountUuid: 'a');
}

void main() {
  final started = DateTime.utc(2026, 10, 6);

  test(
    'uncertain consolidation is scoped, superseded by observation and cleared on lock',
    () {
      final container = ProviderContainer();
      addTearDown(container.dispose);
      final controller = container.read(
        pendingActivityEvidenceProvider.notifier,
      );
      final mark = controller.uncertainSubmissionObserver('a');
      mark('Aa');
      expect(
        container.read(pendingActivityEvidenceProvider).uncertainSubmissions,
        {('a', 'aa')},
      );
      controller.observe(accountUuid: 'a', txids: ['aa']);
      mark('AA');
      expect(
        container.read(pendingActivityEvidenceProvider).uncertainSubmissions,
        isEmpty,
      );
      controller.clear();
      mark('bb');
      expect(
        container.read(pendingActivityEvidenceProvider).uncertainSubmissions,
        isEmpty,
      );
    },
  );

  test('late broadcast cannot restore cleared Activity evidence', () {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    final evidence = container.read(pendingActivityEvidenceProvider.notifier);
    final lateResponse = evidence.broadcastObserver('a');
    evidence.clear();
    evidence.broadcastObserver('a')('current');
    lateResponse('old');
    expect(container.read(pendingActivityEvidenceProvider).observedAt.keys, [
      ('a', 'current'),
    ]);
  });

  test('resume and repeated focus retain original freshness deadline', () {
    var now = started;
    final container = ProviderContainer(
      overrides: [activityEtaClockProvider.overrideWithValue(() => now)],
    );
    addTearDown(container.dispose);
    final evidence = container.read(pendingActivityEvidenceProvider.notifier);
    ActivityEta? label() =>
        container.read(pendingActivityEvidenceProvider).etaFor('a', 'tx', 100);
    evidence.observe(accountUuid: 'a', txids: ['tx']);
    evidence.networkChecked(100);
    evidence.setForeground(false);
    now = started.add(const Duration(seconds: 12));
    evidence.setForeground(true);
    expect(label(), ActivityEta.standard);
    now = started.add(const Duration(seconds: 29));
    evidence.setForeground(true);
    expect(label(), ActivityEta.standard);
    now = started.add(const Duration(seconds: 30));
    evidence.setForeground(true);
    expect(label(), isNull);
    expect(
      container.read(pendingActivityEvidenceProvider).networkCheckedAt,
      started,
    );
    now = started.add(const Duration(minutes: 2));
    evidence.setForeground(false);
    evidence.setForeground(true);
    expect(label(), isNull);
  });

  test(
    'background checks need explicit desktop permission and retain hidden state',
    () {
      var now = started;
      final container = ProviderContainer(
        overrides: [activityEtaClockProvider.overrideWithValue(() => now)],
      );
      addTearDown(container.dispose);
      final controller = container.read(
        pendingActivityEvidenceProvider.notifier,
      );
      controller.observe(accountUuid: 'a', txids: ['tx']);
      controller.networkChecked(100);
      controller.setForeground(false);
      now = started.add(const Duration(minutes: 1));
      controller.networkChecked(101);
      expect(
        container.read(pendingActivityEvidenceProvider).networkCheckedAt,
        started,
      );
      controller.networkChecked(100, allowBackground: true);
      expect(
        container.read(pendingActivityEvidenceProvider).foreground,
        isFalse,
      );
      expect(
        container.read(pendingActivityEvidenceProvider).etaFor('a', 'tx', 100),
        isNull,
      );
      controller.setForeground(true);
      expect(
        container.read(pendingActivityEvidenceProvider).etaFor('a', 'tx', 100),
        ActivityEta.standard,
      );
    },
  );

  test(
    'only observed connectivity failures use the connection fallback',
    () async {
      final sync = FakeSyncNotifier(SyncState());
      final container = ProviderContainer(
        overrides: [syncProvider.overrideWith(() => sync)],
      );
      addTearDown(container.dispose);
      await container.read(syncProvider.future);
      final evidence = container.read(pendingActivityEvidenceProvider.notifier);
      expect(
        container.read(activityPendingFallbackLabelProvider),
        ActivityPendingFallback.checkingStatus,
      );
      evidence.invalidateNetwork(connectionFailed: true);
      evidence.setForeground(false);
      evidence.setForeground(true);
      expect(
        container.read(activityPendingFallbackLabelProvider),
        ActivityPendingFallback.waitingForConnection,
      );
      evidence.networkChecked(100);
      expect(
        container.read(activityPendingFallbackLabelProvider),
        ActivityPendingFallback.checkingStatus,
      );
      for (final message in [
        'database is locked',
        'private status coverage incomplete',
        'chain continuity broken',
        'invalid url',
      ]) {
        sync.emit(SyncState(failure: classifySyncFailure(message)));
        expect(
          container.read(activityPendingFallbackLabelProvider),
          ActivityPendingFallback.checkingStatus,
        );
      }
      sync.emit(
        SyncState(failure: classifySyncFailure('network connection refused')),
      );
      expect(
        container.read(activityPendingFallbackLabelProvider),
        ActivityPendingFallback.waitingForConnection,
      );
    },
  );

  test(
    'estimate requires propagation, a fresh tip, and scanning through it',
    () {
      PendingActivityEvidence evidence({
        DateTime? checked,
        int? tip = 100,
        DateTime? observed,
        DateTime? now,
        bool foreground = true,
      }) => PendingActivityEvidence(
        now: now ?? started,
        networkCheckedAt: checked,
        checkedTip: tip,
        foreground: foreground,
        observedAt: observed == null ? const {} : {('a', 'tx'): observed},
      );
      expect(evidence(checked: started).etaFor('a', 'tx', 100), isNull);
      expect(evidence(observed: started).etaFor('a', 'tx', 100), isNull);
      final ready = evidence(checked: started, observed: started);
      expect(ready.etaFor('a', 'tx', 100), ActivityEta.standard);
      expect(ready.etaFor('other-account', 'tx', 100), isNull);
      expect(ready.etaFor('a', 'other-tx', 100), isNull);
      expect(ready.etaFor('a', 'tx', 99), isNull);
      expect(
        evidence(
          checked: started,
          observed: started,
          now: started.add(kActivityEtaFreshness),
        ).etaFor('a', 'tx', 100),
        isNull,
      );
      expect(
        evidence(
          checked: started,
          observed: started,
          foreground: false,
        ).etaFor('a', 'tx', 100),
        isNull,
      );
      expect(
        evidence(
          checked: started,
          observed: started,
          now: started.subtract(const Duration(seconds: 1)),
        ).etaFor('a', 'tx', 100),
        isNull,
      );
    },
  );

  testWidgets(
    'shared clock expires ETA, duplicate observations preserve wait, and short lifecycle transitions preserve it',
    (tester) async {
      var now = started;
      final container = ProviderContainer(
        overrides: [activityEtaClockProvider.overrideWithValue(() => now)],
      );
      addTearDown(container.dispose);
      final controller = container.read(
        pendingActivityEvidenceProvider.notifier,
      );
      ActivityEta? label() => container
          .read(pendingActivityEvidenceProvider)
          .etaFor('a', 'tx', 100);
      controller.observe(accountUuid: 'a', txids: ['tx']);
      controller.networkChecked(100);
      expect(label(), ActivityEta.standard);
      now = started.add(kActivityEtaFreshness);
      await tester.pump(const Duration(seconds: 30));
      expect(label(), isNull);
      now = started.add(kActivityLongWait);
      controller.observe(accountUuid: 'a', txids: ['tx']);
      controller.networkChecked(100);
      expect(label(), ActivityEta.takingLonger);
      controller.setForeground(false);
      expect(label(), isNull);
      controller.setForeground(true);
      expect(label(), ActivityEta.takingLonger);
      controller.networkChecked(100);
      expect(label(), ActivityEta.takingLonger);
      controller.invalidateNetwork();
      expect(label(), isNull);
      controller.networkChecked(100);
      controller.clear();
      controller.networkChecked(100);
      expect(label(), isNull);
    },
  );

  test(
    'TEX range and long wait use 8 minutes before the funding step confirms',
    () {
      PendingActivityEvidence at(Duration elapsed) => PendingActivityEvidence(
        now: started.add(elapsed),
        networkCheckedAt: started.add(elapsed),
        checkedTip: 100,
        observedAt: {('a', 'tx'): started},
      );
      expect(
        at(const Duration(minutes: 5)).etaFor('a', 'tx', 100),
        ActivityEta.takingLonger,
      );
      expect(
        at(
          const Duration(minutes: 5),
        ).etaFor('a', 'tx', 100, waitingForFunding: true),
        ActivityEta.funding,
      );
      expect(
        at(
          const Duration(minutes: 8),
        ).etaFor('a', 'tx', 100, waitingForFunding: true),
        ActivityEta.takingLonger,
      );
    },
  );

  testWidgets(
    'opposite txid byte orders share evidence and cannot restart its clock',
    (tester) async {
      var now = started;
      final container = ProviderContainer(
        overrides: [activityEtaClockProvider.overrideWithValue(() => now)],
      );
      addTearDown(container.dispose);
      final prefix = '01' * 31;
      final first = '${prefix}02';
      final reverse = '02$prefix';
      final controller = container.read(
        pendingActivityEvidenceProvider.notifier,
      );
      controller.observe(accountUuid: 'a', txids: [first]);
      now = started.add(const Duration(minutes: 5));
      controller.observe(accountUuid: 'a', txids: [reverse]);
      controller.networkChecked(100);
      final evidence = container.read(pendingActivityEvidenceProvider);
      expect(evidence.observedAt, hasLength(1));
      expect(evidence.etaFor('a', reverse, 100), ActivityEta.takingLonger);
      controller.clear();
    },
  );

  test(
    'TEX label follows the hidden funding state and blocks expired dependencies',
    () {
      rust_sync.TransactionInfo tx({BigInt? height, bool? expired = false}) =>
          _tx(
            'child',
            parent: 'parent',
            parentHeight: height,
            parentExpired: expired,
          );
      const labels = {
        'child': ActivityEta.standard,
        'funding:child': ActivityEta.funding,
      };
      expect(
        activityEtaFor(
          transaction: tx(height: BigInt.zero),
          labels: labels,
        ),
        ActivityEta.funding,
      );
      expect(
        activityEtaFor(
          transaction: tx(height: BigInt.one),
          labels: labels,
        ),
        ActivityEta.standard,
      );
      expect(
        activityEtaFor(
          transaction: tx(height: BigInt.zero, expired: true),
          labels: labels,
        ),
        isNull,
      );
      expect(activityEtaFor(transaction: tx(), labels: labels), isNull);
    },
  );

  test('NU7 block spacing shortens estimates and the long-wait cutoff', () {
    PendingActivityEvidence after(Duration elapsed) => PendingActivityEvidence(
      now: started.add(elapsed),
      networkCheckedAt: started.add(elapsed),
      checkedTip: 100,
      observedAt: {('a', 'tx'): started},
    );
    ActivityEta? label(Duration elapsed, {bool funding = false}) =>
        after(elapsed).etaFor(
          'a',
          'tx',
          100,
          waitingForFunding: funding,
          blocksPerReferenceBlock: 3,
        );

    expect(label(Duration.zero), ActivityEta.nu7);
    expect(label(Duration.zero, funding: true), ActivityEta.nu7Funding);
    expect(label(const Duration(seconds: 99)), ActivityEta.nu7);
    expect(label(const Duration(seconds: 100)), ActivityEta.takingLonger);
    expect(
      label(const Duration(seconds: 160), funding: true),
      ActivityEta.takingLonger,
    );
  });

  test('Gift Card ETA covers every leg rather than the representative row', () {
    ActivityEta? label(
      List<rust_sync.TransactionInfo> txs,
      Map<String, ActivityEta> labels,
    ) => giftCardClaimEta(
      ids: {'first', 'second'},
      transactions: txs,
      scannedHeight: 100,
      labels: labels,
    );
    expect(
      label(
        [_tx('first', mined: BigInt.from(99))],
        {'second': ActivityEta.standard},
      ),
      ActivityEta.standard,
    );
    expect(label([_tx('first', mined: BigInt.from(99))], {}), isNull);
    expect(
      label([], {
        'first': ActivityEta.standard,
        'second': ActivityEta.takingLonger,
      }),
      ActivityEta.takingLonger,
    );
    expect(
      label(
        [_tx('first', expired: true)],
        {'first': ActivityEta.standard, 'second': ActivityEta.standard},
      ),
      isNull,
    );
    expect(
      label([
        _tx('first', mined: BigInt.from(99)),
        _tx('second', mined: BigInt.from(99)),
      ], {}),
      isNull,
    );
    expect(
      label(
        [_tx('first', mined: BigInt.from(101))],
        {'second': ActivityEta.standard},
      ),
      isNull,
    );
  });

  test(
    'multi-leg Card ETA survives identical resume lists and rechecks changed status',
    () async {
      final link = VizorPaymentLink(
        label: 'Gift card',
        network: 'mainnet',
        address: 'card',
        amountZatoshi: BigInt.one,
        mnemonic: 'test-only',
        birthdayHeight: 1,
        createdAt: started,
      );
      final record = PaymentLinkReceivedRecord.fromLink(link).copyWith(
        status: PaymentLinkReceivedStatus.receiving,
        destinationAccountUuid: 'a',
        claimTxids: 'first,second',
        claimSubmittedAt: started,
      );
      final index = GiftCardActivityIndex.forAccount(
        accountUuid: 'a',
        createdRecords: [],
        receivedRecords: [record],
      );
      for (final fail in [false, true]) {
        final completer = Completer<List<rust_sync.TransactionInfo>>();
        final refreshed = Completer<List<rust_sync.TransactionInfo>>();
        var reads = 0;
        final sync = FakeSyncNotifier(
          SyncState(
            accountUuid: 'a',
            hasAccountScopedData: true,
            isSyncComplete: true,
            scannedHeight: 100,
            chainTipHeight: 100,
            recentTransactions: [
              _tx('first', mined: BigInt.from(99)),
              _tx('second'),
            ],
          ),
        );
        final container = ProviderContainer(
          overrides: [
            appBootstrapProvider.overrideWithValue(AppBootstrapState.empty),
            accountProvider.overrideWith(_Accounts.new),
            syncProvider.overrideWith(() => sync),
            activityEtaClockProvider.overrideWithValue(() => started),
            giftCardActivityIndexProvider(
              'a',
            ).overrideWith((ref) async => index),
            swapActivityRecordsProvider('a').overrideWith((ref) async => []),
            activityEtaClaimHistoryLoaderProvider.overrideWithValue((
              account,
              network,
              txids,
            ) {
              expect(account, 'a');
              reads++;
              return reads == 1 ? completer.future : refreshed.future;
            }),
          ],
        );
        addTearDown(container.dispose);
        await container.read(accountProvider.future);
        await container.read(syncProvider.future);
        await container.read(giftCardActivityIndexProvider('a').future);
        await container.read(swapActivityRecordsProvider('a').future);
        final controller = container.read(
          pendingActivityEvidenceProvider.notifier,
        );
        controller.observe(accountUuid: 'a', txids: ['first', 'second']);
        controller.networkChecked(100);
        expect(
          container.read(activityEtaLabelsProvider)['gift-card:card'],
          isNull,
        );
        final load = container.read(activityEtaClaimHistoryProvider.future);
        if (fail) {
          completer.completeError(StateError('history unavailable'));
          await expectLater(load, throwsStateError);
        } else {
          completer.complete([
            _tx('first', mined: BigInt.from(99)),
            _tx('second'),
          ]);
          await load;
        }
        expect(
          container.read(activityEtaLabelsProvider)['gift-card:card'],
          fail ? isNull : ActivityEta.standard,
        );
        if (!fail) {
          final snapshot = container.read(syncProvider).value!;
          sync.emit(
            snapshot.copyWith(
              recentTransactions: [
                _tx('first', mined: BigInt.from(99)),
                _tx('second'),
              ],
            ),
          );
          await container.pump();
          expect(reads, 1);
          expect(
            container.read(activityEtaLabelsProvider)['gift-card:card'],
            ActivityEta.standard,
          );
          sync.emit(
            snapshot.copyWith(
              recentTransactions: [
                _tx('first', mined: BigInt.from(99)),
                _tx('second', mined: BigInt.from(100)),
              ],
            ),
          );
          expect(
            container.read(activityEtaLabelsProvider)['gift-card:card'],
            isNull,
          );
          final nextRead = container.read(
            activityEtaClaimHistoryProvider.future,
          );
          expect(reads, 2);
          refreshed.complete([
            _tx('first', mined: BigInt.from(99)),
            _tx('second', mined: BigInt.from(100)),
          ]);
          await nextRead;
          expect(
            container.read(activityEtaLabelsProvider)['gift-card:card'],
            isNull,
          );
        }
        controller.clear();
      }
    },
  );

  test(
    'a visible refunded Pay deposit remains excluded from ordinary ETA',
    () async {
      final id = '01' * 31 + '02';
      final record = SwapIntentRecord(
        id: 'pay',
        providerLabel: 'NEAR Intents',
        pairText: 'ZEC -> USDC',
        sellAmountText: '1 ZEC',
        receiveEstimateText: '1 USDC',
        status: SwapIntentStatus.refunded,
        nextAction: 'Refunded',
        direction: SwapDirection.zecToExternal,
        externalAsset: SwapAsset.usdc,
        payMode: true,
        depositTxHash: id,
        createdAt: started,
        updatedAt: started,
      );
      final container = ProviderContainer(
        overrides: [
          swapFeatureEnabledProvider.overrideWithValue(true),
          accountProvider.overrideWith(_Accounts.new),
          swapActivityRecordsProvider(
            'a',
          ).overrideWith((ref) async => [record]),
        ],
      );
      addTearDown(container.dispose);
      await container.read(accountProvider.future);
      await container.read(swapActivityRecordsProvider('a').future);
      expect(
        container.read(activityEtaExcludedTxidsProvider),
        contains(activityTxidKey(id)),
      );
    },
  );

  test(
    'while swaps are off no swap is read and every row keeps its ETA',
    () async {
      var reads = 0;
      final sync = FakeSyncNotifier(
        SyncState(
          accountUuid: 'a',
          hasAccountScopedData: true,
          isSyncComplete: true,
          scannedHeight: 100,
          chainTipHeight: 100,
        ),
      );
      final container = ProviderContainer(
        overrides: [
          swapFeatureEnabledProvider.overrideWithValue(false),
          accountProvider.overrideWith(_Accounts.new),
          giftCardActivityIndexProvider(
            'a',
          ).overrideWith((ref) async => GiftCardActivityIndex.empty),
          swapActivityRecordsProvider('a').overrideWith((ref) async {
            reads++;
            return const <SwapIntentRecord>[];
          }),
          syncProvider.overrideWith(() => sync),
          activityEtaClockProvider.overrideWithValue(() => started),
        ],
      );
      addTearDown(container.dispose);
      await container.read(accountProvider.future);
      await container.read(syncProvider.future);
      final evidence = container.read(pendingActivityEvidenceProvider.notifier);
      evidence.observe(accountUuid: 'a', txids: ['tx']);
      evidence.networkChecked(100);
      await container.read(giftCardActivityIndexProvider('a').future);

      expect(container.read(activityEtaExcludedTxidsProvider), isEmpty);
      // The estimate shows without waiting on swap records.
      expect(
        container.read(activityEtaLabelsProvider)['tx'],
        ActivityEta.standard,
      );
      expect(reads, 0);
    },
  );

  test(
    'Home and Activity consume only complete account-scoped sync snapshots',
    () async {
      final synced = SyncState(
        accountUuid: 'a',
        hasAccountScopedData: true,
        isSyncComplete: true,
        scannedHeight: 100,
        chainTipHeight: 100,
      );
      final sync = FakeSyncNotifier(synced);
      final container = ProviderContainer(
        overrides: [
          accountProvider.overrideWith(_Accounts.new),
          giftCardActivityIndexProvider(
            'a',
          ).overrideWith((ref) async => GiftCardActivityIndex.empty),
          swapFeatureEnabledProvider.overrideWithValue(true),
          swapActivityRecordsProvider('a').overrideWith((ref) async => []),
          syncProvider.overrideWith(() => sync),
          activityEtaClockProvider.overrideWithValue(() => started),
        ],
      );
      addTearDown(container.dispose);
      await container.read(accountProvider.future);
      await container.read(syncProvider.future);
      final evidence = container.read(pendingActivityEvidenceProvider.notifier);
      evidence.observe(accountUuid: 'a', txids: ['tx']);
      evidence.observe(accountUuid: 'b', txids: ['foreign']);
      evidence.networkChecked(100);
      await container.read(giftCardActivityIndexProvider('a').future);
      await container.read(swapActivityRecordsProvider('a').future);
      expect(
        container.read(activityEtaLabelsProvider)['tx'],
        ActivityEta.standard,
      );
      for (final unavailable in [
        synced.copyWith(isSyncing: true),
        synced.copyWith(isSyncComplete: false),
        synced.copyWith(scannedHeight: 99),
        SyncState(
          accountUuid: 'b',
          hasAccountScopedData: true,
          isSyncComplete: true,
          scannedHeight: 100,
        ),
        SyncState(accountUuid: 'a', isSyncComplete: true, scannedHeight: 100),
      ]) {
        sync.emit(unavailable);
        expect(container.read(activityEtaLabelsProvider), isEmpty);
      }
    },
  );
}

rust_sync.TransactionInfo _tx(
  String id, {
  BigInt? mined,
  bool expired = false,
  String? parent,
  BigInt? parentHeight,
  bool? parentExpired,
}) => rust_sync.TransactionInfo(
  amountIncludesFee: false,
  detailsComplete: true,
  feeState: rust_sync.TransactionFeeState.known,
  provisional: false,
  txidHex: id,
  minedHeight: mined ?? BigInt.zero,
  expiredUnmined: expired,
  accountBalanceDelta: 0,
  fee: BigInt.zero,
  blockTime: BigInt.zero,
  isTransparent: false,
  txKind: mined == null ? 'receiving' : 'received',
  displayAmount: BigInt.one,
  displayPool: 'shielded',
  createdTime: BigInt.zero,
  fundingParentTxid: parent,
  fundingParentMinedHeight: parentHeight,
  fundingParentExpired: parentExpired,
);
