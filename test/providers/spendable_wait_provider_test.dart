import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zcash_wallet/src/features/send/models/send_funding.dart';
import 'package:zcash_wallet/src/core/zcash/block_spacing.dart';
import 'package:zcash_wallet/src/core/zcash/spendable_wait.dart';
import 'package:zcash_wallet/src/features/migration/providers/ironwood_migration_announcement_provider.dart';
import 'package:zcash_wallet/src/providers/block_spacing_provider.dart';
import 'package:zcash_wallet/src/providers/spendable_wait_provider.dart';
import 'package:zcash_wallet/src/providers/sync_failure.dart';
import 'package:zcash_wallet/src/providers/sync_provider.dart';
import 'package:zcash_wallet/src/rust/api/sync.dart' as rust_sync;

const _account = 'account-1';
const _tip = 1000;
final _zec = BigInt.from(100000000);

void main() {
  ProviderContainer container(SyncState state) {
    final container = ProviderContainer(
      overrides: [
        syncProvider.overrideWith(() => _SyncNotifier(state)),
        blockSpacingProvider.overrideWithValue(
          const BlockSpacing(
            preNu7BlockSeconds: 75,
            nu7BlockSeconds: 25,
            nu7ActivationHeight: 1,
          ),
        ),
        ironwoodHomeMigrationPresentationProvider.overrideWithValue(
          const IronwoodHomeMigrationCtaState.hidden(),
        ),
      ],
    );
    addTearDown(container.dispose);
    return container;
  }

  SyncState state({
    SyncFailure? failure,
    List<rust_sync.PendingSpendableEntry>? entries,
    int scannedHeight = _tip,
    int? chainTipHeight,
  }) => SyncState(
    failure: failure,
    accountUuid: _account,
    hasAccountScopedData: true,
    isSyncComplete: true,
    scannedHeight: scannedHeight,
    chainTipHeight: chainTipHeight ?? scannedHeight,
    spendableBalance: _zec,
    orchardPendingBalance: _zec,
    pendingSpendable: PendingSpendable(
      tipHeight: _tip,
      entries:
          entries ??
          [
            rust_sync.PendingSpendableEntry(
              pool: 'ironwood',
              txidHex: 'received',
              isChange: false,
              value: _zec,
              blocksUntilSpendable: 5,
              confirmations: 1,
            ),
          ],
    ),
  );

  test('a balance with a confirming receipt states its wait', () async {
    final c = container(state());
    await c.read(syncProvider.future);
    final sub = c.listen(spendableWaitProvider(_account), (_, _) {});
    addTearDown(sub.close);

    final wait = sub.read()!;
    expect(wait.availableNow, _zec);
    expect(wait.receivedWaiting, _zec);
    expect(wait.wait, const AvailableIn.minutes(1, 3));

    final receipts = c.listen(
      receivedSpendableWaitsProvider(_account),
      (_, _) {},
    );
    addTearDown(receipts.close);
    expect(receipts.read()['received']?.confirmations, 1);
    expect(receipts.read()['received']?.requiredConfirmations, 6);
  });

  test('blocks scanned past the balance read shorten the wait', () async {
    for (final (ahead, wait, confirmations) in [
      (1, const AvailableIn.minutes(1, 2), 2),
      (3, const AvailableIn.underMinute(), 4),
      (10, const AvailableIn.underMinute(), 6),
    ]) {
      final c = container(state(scannedHeight: _tip + ahead));
      await c.read(syncProvider.future);
      final sub = c.listen(spendableWaitProvider(_account), (_, _) {});
      final receipts = c.listen(
        receivedSpendableWaitsProvider(_account),
        (_, _) {},
      );

      expect(sub.read()!.receivedWait, wait, reason: '$ahead blocks ahead');
      expect(sub.read()!.receivedWaiting, _zec);
      expect(receipts.read()['received']!.confirmations, confirmations);
      expect(receipts.read()['received']!.requiredConfirmations, 6);
      sub.close();
      receipts.close();
    }
  });

  test('blocks the wallet has not scanned do not shorten the wait', () async {
    final c = container(state(chainTipHeight: _tip + 500));
    await c.read(syncProvider.future);
    final sub = c.listen(spendableWaitProvider(_account), (_, _) {});
    addTearDown(sub.close);
    final receipts = c.listen(
      receivedSpendableWaitsProvider(_account),
      (_, _) {},
    );
    addTearDown(receipts.close);

    expect(sub.read()!.receivedWait, const AvailableIn.minutes(1, 3));
    expect(receipts.read()['received']!.confirmations, 1);
  });

  test('pending value the wallet lists no wait for is not waiting', () async {
    final c = container(state(entries: const []));
    await c.read(syncProvider.future);
    final sub = c.listen(spendableWaitProvider(_account), (_, _) {});
    addTearDown(sub.close);

    expect(sub.read()!.hasWait, isFalse);
    expect(sub.read()!.total, _zec);
  });

  test('a failed sync states nothing', () async {
    final c = container(
      state(
        failure: const SyncFailure(
          kind: SyncFailureKind.network,
          rawMessage: 'offline',
        ),
      ),
    );
    await c.read(syncProvider.future);
    final sub = c.listen(spendableWaitProvider(_account), (_, _) {});
    addTearDown(sub.close);
    final receipts = c.listen(
      receivedSpendableWaitsProvider(_account),
      (_, _) {},
    );
    addTearDown(receipts.close);

    expect(sub.read(), isNull);
    expect(receipts.read(), isEmpty);
  });

  test('waits and available balances stay on their funding source', () async {
    final entries = [
      for (final pool in ['orchard', 'ironwood', 'quantum_safe'])
        rust_sync.PendingSpendableEntry(
          pool: pool,
          txidHex: pool,
          isChange: false,
          value: _zec,
          blocksUntilSpendable: 5,
          confirmations: 1,
        ),
      rust_sync.PendingSpendableEntry(
        pool: 'quantum_safe',
        txidHex: 'change',
        isChange: true,
        value: _zec,
        blocksUntilSpendable: 2,
        confirmations: 4,
      ),
    ];
    final c = container(
      state(entries: entries).copyWith(
        ironwoodBalance: BigInt.zero,
        hasQuantumSafeBalanceData: true,
        quantumSafeBalance: _zec * BigInt.two,
      ),
    );
    await c.read(syncProvider.future);
    SpendableWait read(SendFunding f) => c.read(waitForFunding(_account, f))!;
    expect(read(SendFunding.shielded).waiting, _zec * BigInt.two);
    expect(read(SendFunding.ironwood).availableNow, BigInt.zero);
    expect(read(SendFunding.ironwood).waiting, _zec);
    expect(read(SendFunding.vault).availableNow, _zec * BigInt.two);
    expect(read(SendFunding.vault).receivedWaiting, _zec);
    expect(read(SendFunding.vault).changeWaiting, _zec);
    expect(
      c.read(receivedSpendableWaitsProvider(_account)).keys,
      unorderedEquals(['orchard', 'ironwood', 'quantum_safe']),
    );
    expect(c.read(waitForFunding('other', SendFunding.vault)), isNull);
    final stale = container(state(entries: entries));
    await stale.read(syncProvider.future);
    expect(stale.read(waitForFunding(_account, SendFunding.vault)), isNull);
    expect(
      stale.read(receivedSpendableWaitsProvider(_account)),
      isNot(contains('quantum_safe')),
    );
  });

  test('another account reads no wait from this balance', () async {
    final c = container(state());
    await c.read(syncProvider.future);
    final sub = c.listen(spendableWaitProvider('account-2'), (_, _) {});
    addTearDown(sub.close);

    expect(sub.read(), isNull);
  });

  test('locked shielded notes report as reserved on their funding source', () async {
    final c = container(
      state(entries: const []).copyWith(
        spendableBalance: BigInt.zero,
        ironwoodBalance: BigInt.zero,
        orchardLockedBalance: _zec,
        ironwoodLockedBalance: _zec * BigInt.two,
        hasQuantumSafeBalanceData: true,
        quantumSafeBalance: _zec,
      ),
    );
    await c.read(syncProvider.future);
    final shielded = c.read(waitForFunding(_account, SendFunding.shielded))!;
    final ironwood = c.read(waitForFunding(_account, SendFunding.ironwood))!;
    final vault = c.read(waitForFunding(_account, SendFunding.vault))!;

    expect(shielded.reserved, _zec * BigInt.from(3));
    expect(shielded.hasWait, isTrue);
    expect(shielded.wait, isNull);
    expect(shielded.total, _zec * BigInt.from(3));

    expect(ironwood.reserved, _zec * BigInt.two);
    expect(ironwood.hasWait, isTrue);
    expect(ironwood.total, _zec * BigInt.two);

    expect(vault.reserved, BigInt.zero);
    expect(vault.hasWait, isFalse);
  });
}

class _SyncNotifier extends SyncNotifier {
  _SyncNotifier(this._state);

  final SyncState _state;

  @override
  Future<SyncState> build() async => _state;
}
