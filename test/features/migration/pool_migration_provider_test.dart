import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zcash_wallet/src/app_bootstrap.dart';
import 'package:zcash_wallet/src/core/config/rpc_endpoint_config.dart';
import 'package:zcash_wallet/src/core/l10n/app_language.dart';
import 'package:zcash_wallet/src/core/l10n/l10n.dart';
import 'package:zcash_wallet/src/core/storage/app_secure_store.dart';
import 'package:zcash_wallet/src/core/theme/app_theme.dart';
import 'package:zcash_wallet/src/features/keystone/widgets/keystone_new_keys.dart';
import 'package:zcash_wallet/src/features/migration/models/pool_crossing.dart';
import 'package:zcash_wallet/src/features/migration/providers/pool_migration_provider.dart';
import 'package:zcash_wallet/src/features/migration/services/pool_migration_service.dart';
import 'package:zcash_wallet/src/features/migration/widgets/pool_migration_home_cta.dart';
import 'package:zcash_wallet/src/features/onboarding/vault/vault_new_keys_provider.dart';
import 'package:zcash_wallet/src/providers/account_provider.dart';
import 'package:zcash_wallet/src/providers/sync_provider.dart';
import 'package:zcash_wallet/src/rust/api/pool_migration.dart' as rust_pool;
import 'package:zcash_wallet/src/rust/api/sync.dart' as rust_sync;

import '../../fakes/fake_sync_notifier.dart';
import '../../support/test_l10n.dart';

const _crossing = PoolCrossing.saplingToIronwood;
const _software = 'software';
const _other = 'other';
const _vault = 'vault';
const _ledger = 'ledger';
const _keystone = 'keystone';

void main() {
  late _Service service;
  late FakeSyncNotifier sync;
  late ProviderContainer container;
  var keysMissing = false;
  var vaultMissing = false;

  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    service = _Service();
  });

  Future<void> settle() async {
    for (var i = 0; i < 20; i++) {
      await Future<void>.delayed(Duration.zero);
    }
  }

  /// Opens the app on [account] with [state].
  Future<void> launch(
    SyncState state, {
    String account = _software,
    bool listen = true,
    Future<bool>? vaultLookup,
  }) async {
    container = ProviderContainer(
      overrides: [
        appBootstrapProvider.overrideWithValue(_bootstrap(account)),
        accountProvider.overrideWith(_Accounts.new),
        syncProvider.overrideWith(() => sync = FakeSyncNotifier(state)),
        poolMigrationServiceProvider.overrideWithValue(service),
        vaultShieldedKeysMissingProvider.overrideWith(
          (_, _) => vaultLookup ?? Future.value(vaultMissing),
        ),
        keystoneNewKeysLookupProvider.overrideWith((_, _) async => keysMissing),
        poolPauseProvider.overrideWith2(
          (crossing) => PoolPauseNotifier(
            crossing,
            store: AppSecureStore.testing(
              storage: const FlutterSecureStorage(),
            ),
          ),
        ),
      ],
    );
    addTearDown(container.dispose);
    if (listen) {
      container.listen(poolMigrationOfferProvider(_crossing), (_, _) {});
      container.listen(unmovablePoolBalanceProvider(_crossing), (_, _) {});
    }
    await settle();
  }

  PoolMigrationOffer? offer() =>
      container.read(poolMigrationOfferProvider(_crossing));

  testWidgets('Home takes in what changed while another page covered it', (
    tester,
  ) async {
    await tester.runAsync(() => launch(_state(spendable: 300), listen: false));
    final covered = ValueNotifier(false);
    addTearDown(covered.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          localizationsDelegates: appLocalizationsDelegates,
          home: AppTheme(
            data: AppThemeData.light,
            child: Column(
              children: [
                // The rest of the app never stops watching these.
                Consumer(
                  builder: (_, ref, child) {
                    ref
                      ..watch(accountProvider)
                      ..watch(syncProvider);
                    return child!;
                  },
                  child: const SizedBox.shrink(),
                ),
                ValueListenableBuilder(
                  valueListenable: covered,
                  builder: (_, covered, child) =>
                      TickerMode(enabled: !covered, child: child!),
                  child: Consumer(
                    builder: (context, ref, _) => Column(
                      children: [
                        for (final cta in watchPoolMigrationHomeCtas(
                          ref,
                          context.l10n,
                        ))
                          Text(cta.label),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(offer()?.plan?.accountUuid, _software);

    covered.value = true;
    await tester.pump();
    (container.read(accountProvider.notifier) as _Accounts).select(_other);
    sync.emit(
      _state(
        account: _other,
        spendable: 70,
        transactions: [_move(minedHeight: 90)],
      ),
    );
    await tester.pumpAndSettle();
    covered.value = false;
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(offer()?.plan?.accountUuid, _other);
  });

  test('a payment takes Orchard funds only when it needs them', () {
    final sync = SyncState(
      accountUuid: _software,
      ironwoodBalance: BigInt.from(500),
      orchardBalance: BigInt.from(200),
      oldKeys: rust_sync.OldKeysBalance(
        spendable: BigInt.from(300),
        pending: BigInt.zero,
        switched: true,
      ),
    );
    PoolCrossing before(int amount, SyncState sync) =>
        PoolCrossing.keySwitchBefore(BigInt.from(amount), sync);

    expect(before(400, sync), PoolCrossing.ironwoodToNewKeys);
    expect(before(600, sync), PoolCrossing.orchardToNewKeys);
    // Without old Ironwood funds only the Orchard ones are left to move.
    expect(
      before(
        400,
        sync.copyWith(
          oldKeys: rust_sync.OldKeysBalance(
            spendable: BigInt.zero,
            pending: BigInt.zero,
            switched: true,
          ),
        ),
      ),
      PoolCrossing.orchardToNewKeys,
    );
  });

  test(
    'an account that uses its new keys is not told that paying upgrades',
    () {
      String tagline({required bool switched}) => PoolCrossingFunds.ironwood
          .introduction(testL10n, '1 ZEC', switched: switched)
          .tagline;

      expect(tagline(switched: false), contains('your next payment'));
      expect(tagline(switched: true), isNot(contains('payment')));
    },
  );

  test('offers what a synced account can move', () async {
    await launch(_state(spendable: 300));
    expect(offer()?.plan?.accountUuid, _software);
    expect(offer()?.plan?.inputZatoshi, BigInt.from(300));
    expect(offer()?.plan?.receivedZatoshi, BigInt.from(296));
    expect(offer()?.paused, isFalse);
  });

  test(
    'offers nothing for an empty pool or one worth no transaction',
    () async {
      await launch(_state(spendable: 0));
      expect(offer(), isNull);
      expect(service.reads, 0);

      service.worthMoving = false;
      sync.emit(_state(spendable: 3));
      await settle();
      expect(service.reads, 1);
      expect(offer(), isNull);
    },
  );

  test('keeps the offer while a new block makes the balance pending', () async {
    await launch(_state(spendable: 300));
    final offers = <PoolMigrationOffer?>[];
    container.listen(
      poolMigrationOfferProvider(_crossing),
      (_, next) => offers.add(next),
    );

    sync.emit(_state(pending: 300, syncing: true, complete: false));
    await settle();
    sync.emit(_state(spendable: 300));
    await settle();

    expect(offer()?.plan?.inputZatoshi, BigInt.from(300));
    expect(offers, isNot(contains(null)));
  });

  test('waits for a first scan, which can show spent notes', () async {
    await launch(
      _state(spendable: 300, syncing: true, complete: false, known: false),
    );
    expect(offer(), isNull);
    expect(service.reads, 0);

    sync.emit(_state(spendable: 300));
    await settle();
    expect(offer(), isNotNull);
  });

  test('offers nothing on a balance restored from the last run', () async {
    await launch(
      SyncState(
        accountUuid: _software,
        hasCachedBalance: true,
        isSyncComplete: true,
        saplingBalance: BigInt.from(300),
      ),
    );
    expect(offer(), isNull);
    expect(service.reads, 0);
  });

  test('withdraws the offer once the pool is empty, even mid-sync', () async {
    await launch(_state(spendable: 300));
    sync.emit(_state(syncing: true, complete: false));
    await settle();
    expect(offer(), isNull);
  });

  test("never shows one account's offer on another", () async {
    await launch(_state(spendable: 300));
    final accounts = container.read(accountProvider.notifier) as _Accounts;
    accounts.select(_other);
    expect(offer(), isNull);
    sync.emit(_state(account: _other, spendable: 70));
    await settle();
    expect(offer()?.plan?.accountUuid, _other);
    expect(offer()?.plan?.inputZatoshi, BigInt.from(70));
  });

  group('after a refusal', () {
    Future<void> refuse({required int at, String? txid}) =>
        container.read(poolPauseProvider(_crossing).notifier).report(at, txid);

    test('says so across launches and still offers the move', () async {
      await launch(_state(spendable: 300));
      await refuse(at: 60, txid: _refusedAsSent);
      await settle();
      expect(offer()?.paused, isTrue);

      await launch(_state(spendable: 300));
      expect(offer()?.paused, isTrue);
      expect(offer()?.plan, isNotNull);
    });

    test('offers nothing to move until the refused one expires', () async {
      await launch(_state(spendable: 300));
      await refuse(at: 60, txid: _refusedAsSent);
      service.worth = 100;
      sync.emit(
        _state(
          spendable: 100,
          transactions: [
            _move(minedHeight: 0, txid: _refusedInHistory, amount: 196),
          ],
        ),
      );
      await settle();
      expect(offer()?.plan, isNull);
      expect(offer()?.amount, BigInt.from(296));
      expect(offer()?.paused, isTrue);

      // Known again after a restart.
      await launch(
        _state(
          transactions: [
            _move(minedHeight: 0, txid: _refusedInHistory, amount: 196),
          ],
        ),
      );
      expect(offer()?.plan, isNull);
      expect(offer()?.amount, BigInt.from(196));

      service.worth = 300;
      sync.emit(
        _state(
          spendable: 300,
          transactions: [
            _move(
              minedHeight: 0,
              txid: _refusedInHistory,
              amount: 196,
              expired: true,
            ),
          ],
        ),
      );
      await settle();
      expect(offer()?.plan?.inputZatoshi, BigInt.from(300));
      expect(offer()?.paused, isTrue);
    });

    test('does not hold back for a retry that a server took', () async {
      await launch(_state(spendable: 300));
      await refuse(at: 60, txid: _refusedAsSent);
      sync.emit(
        _state(
          transactions: [
            _move(minedHeight: 0, txid: _retryInHistory, amount: 296),
            _move(
              minedHeight: 0,
              txid: _refusedInHistory,
              amount: 296,
              expired: true,
            ),
          ],
        ),
      );
      await settle();
      expect(offer(), isNull);
    });

    test('forgets it only when a later move is mined', () async {
      await launch(_state(spendable: 300));
      await refuse(at: 60);

      for (final moves in [
        [_move(minedHeight: 60)],
        [_move(minedHeight: 0)],
        [_move(minedHeight: 0, expired: true)],
        [_move(minedHeight: 70, source: 'orchard')],
      ]) {
        sync.emit(_state(spendable: 300, transactions: moves));
        await settle();
        expect(offer()?.paused, isTrue, reason: '$moves');
      }

      sync.emit(
        _state(
          spendable: 300,
          transactions: [
            _move(minedHeight: 0),
            // As Rust reports a move from NU9 on.
            _move(minedHeight: 61, kind: 'vault_deposit'),
          ],
        ),
      );
      await settle();
      expect(offer()?.paused, isFalse);
      await launch(_state(spendable: 300));
      expect(offer()?.paused, isFalse);
    });
  });

  test('scans a Keystone for its new keys once there are any', () async {
    await launch(_state(account: _keystone), account: _keystone);
    keysMissing = true;
    bool missing() => container.read(keystoneNewKeysMissingProvider);
    container.listen(keystoneNewKeysMissingProvider, (_, _) {});
    await settle();
    expect(missing(), isFalse);

    sync.emit(
      _state(
        account: _keystone,
        oldKeys: rust_sync.OldKeysBalance(
          spendable: BigInt.zero,
          pending: BigInt.zero,
          switched: false,
        ),
      ),
    );
    await settle();
    expect(missing(), isTrue);

    keysMissing = false;
    container.invalidate(keystoneNewKeysLookupProvider(_keystone));
    await settle();
    expect(missing(), isFalse);
  });

  test('Vault asks for shielded keys at NU9 until rescan', () async {
    await launch(_state(account: _vault), account: _vault);
    vaultMissing = true;
    bool? missing() => container.read(vaultNewKeysMissingProvider);
    container.listen(vaultNewKeysMissingProvider, (_, _) {});
    await settle();
    expect(missing(), isFalse);
    sync.emit(
      _state(
        account: _vault,
        oldKeys: rust_sync.OldKeysBalance(
          spendable: BigInt.one,
          pending: BigInt.zero,
          switched: false,
        ),
      ),
    );
    await settle();
    expect(missing(), isTrue);
    vaultMissing = false;
    container.invalidate(vaultShieldedKeysMissingProvider(_vault));
    await settle();
    expect(missing(), isFalse);
  });

  testWidgets('Home keeps the old-keys move after a Vault lookup error', (
    tester,
  ) async {
    final lookup = Completer<bool>();
    const crossing = PoolCrossing.ironwoodToNewKeys;
    await tester.runAsync(
      () => launch(
        _state(
          account: _vault,
          oldKeys: rust_sync.OldKeysBalance(
            spendable: BigInt.from(300),
            pending: BigInt.zero,
            switched: false,
          ),
        ),
        account: _vault,
        vaultLookup: lookup.future,
      ),
    );
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          localizationsDelegates: appLocalizationsDelegates,
          home: AppTheme(
            data: AppThemeData.light,
            child: Consumer(
              builder: (context, ref, _) => Column(
                children: [
                  for (final cta in watchPoolMigrationHomeCtas(
                    ref,
                    context.l10n,
                  ))
                    Text(cta.label, key: ValueKey(cta.route)),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final move = find.byKey(ValueKey<String?>(crossing.introRoute));
    expect(container.read(vaultNewKeysMissingProvider), isNull);
    expect(move, findsNothing);
    lookup.completeError(StateError('Profile unavailable'));
    await tester.pumpAndSettle();
    expect(
      container.read(vaultShieldedKeysMissingProvider(_vault)).hasError,
      isTrue,
    );
    expect(container.read(vaultNewKeysMissingProvider), isFalse);
    expect(move, findsOneWidget);
  });

  test('knows which signers can make each move', () {
    Set<HardwareSignerKind?> movers(PoolCrossing crossing, SyncState sync) => {
      for (final signer in [null, ...HardwareSignerKind.values])
        if (crossing.movableBy(signer, sync)) signer,
    };
    const vault = HardwareSignerKind.vault;
    const keystone = HardwareSignerKind.keystone;
    const ledger = HardwareSignerKind.ledger;
    final nu9 = _state(
      oldKeys: rust_sync.OldKeysBalance(
        spendable: BigInt.one,
        pending: BigInt.zero,
        switched: false,
      ),
    );
    expect(movers(PoolCrossing.orchardToIronwood, _state()), {
      null,
      keystone,
      ledger,
      vault,
    });
    expect(movers(PoolCrossing.saplingToIronwood, _state()), {null, vault});
    expect(movers(PoolCrossing.saplingToIronwood, nu9), {null});
    expect(movers(PoolCrossing.orchardToNewKeys, nu9), {null, keystone, vault});
    expect(movers(PoolCrossing.ironwoodToNewKeys, nu9), {
      null,
      keystone,
      vault,
    });
  });

  test('moves the Orchard and the Ironwood funds of old keys apart', () {
    List<String> offered({int orchard = 0, int ironwood = 0, bool nu9 = true}) {
      final sync = _state(
        oldKeys: nu9
            ? rust_sync.OldKeysBalance(
                spendable: BigInt.from(ironwood),
                pending: BigInt.zero,
                switched: false,
              )
            : null,
      ).copyWith(orchardPendingBalance: BigInt.from(orchard));
      return [
        for (final crossing in PoolCrossing.introduced)
          if (crossing.holdsFundsIn(sync))
            crossing.funds(sync).offer(testL10n, '2 ZEC'),
      ];
    }

    const orchard = 'Migrate 2 ZEC from Orchard';
    const ironwood = 'Upgrade 2 ZEC in Ironwood';
    expect(offered(orchard: 2, ironwood: 2), [orchard, ironwood]);
    expect(offered(orchard: 2), [orchard]);
    expect(offered(ironwood: 2), [ironwood]);
    expect(offered(orchard: 2, nu9: false), isEmpty);
  });

  group('key switches', () {
    const keys = PoolCrossing.ironwoodToNewKeys;

    /// Home's banners, with whether each opens something.
    Future<List<(String, bool)>> banners(WidgetTester tester) async {
      late List<PoolMigrationHomeCta> ctas;
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: Consumer(
            builder: (_, ref, _) {
              ctas = watchPoolMigrationHomeCtas(ref, testL10n);
              return const SizedBox.shrink();
            },
          ),
        ),
      );
      await tester.runAsync(settle);
      await tester.pumpAndSettle();
      return [for (final cta in ctas) (cta.label, cta.route != null)];
    }

    SyncState funds({bool syncing = false, int orchard = 0, int old = 300}) =>
        _state(
          syncing: syncing,
          oldKeys: rust_sync.OldKeysBalance(
            spendable: BigInt.from(old),
            pending: BigInt.zero,
            switched: false,
          ),
        ).copyWith(orchardBalance: BigInt.from(orchard));

    test('are made one at a time', () async {
      service.keySwitches = [100, 100, 50];
      final plan = await service.readPlan(_software, keys);
      expect(plan.batches, hasLength(1));
      expect(plan.inputZatoshi, BigInt.from(100));
      expect(plan.heldZatoshi, BigInt.from(250));
      expect(plan.keySwitches?.total, 3);
    });

    testWidgets('count up on Home, each once the last is mined', (
      tester,
    ) async {
      service.keySwitches = [100, 100, 50];
      await tester.runAsync(() => launch(funds(), listen: false));
      expect(await banners(tester), [('Ironwood: upgrade 1 of 3', true)]);

      // The first is sent.
      service
        ..keySwitches = [100, 50]
        ..confirming = true;
      sync.emit(funds(syncing: true));
      expect(await banners(tester), [('Confirming your upgrade', false)]);

      // The next block has it. The balance at old keys stays the same.
      service
        ..done = 1
        ..confirming = false;
      sync.emit(funds());
      expect(await banners(tester), [('Ironwood: 1 of 3 upgraded', true)]);
    });

    testWidgets('of both pools wait for the last one', (tester) async {
      service.keySwitches = [100, 100];
      await tester.runAsync(() => launch(funds(orchard: 200), listen: false));
      expect(await banners(tester), [
        ('Orchard: upgrade 1 of 2', true),
        ('Ironwood: upgrade 1 of 2', true),
      ]);

      // An Ironwood one is sent. Only the Ironwood balance changes, and no
      // sync runs until the next block.
      service.confirming = true;
      sync.emit(funds(orchard: 200, old: 200));
      expect(await banners(tester), [('Confirming your upgrade', false)]);
    });

    testWidgets('name the amount if one is enough', (tester) async {
      service.keySwitches = [300000000];
      await tester.runAsync(() => launch(funds(), listen: false));
      expect(await banners(tester), [('Upgrade 3.00 ZEC in Ironwood', true)]);
    });
  });

  test('offers a Vault move without the unsupported device warning', () async {
    await launch(_state(account: _vault, spendable: 300), account: _vault);
    expect(offer()?.plan?.accountUuid, _vault);
    expect(container.read(unmovablePoolBalanceProvider(_crossing)), isNull);
  });

  test('names what a hardware account cannot move', () async {
    service.worthMoving = false;
    await launch(
      _state(account: _ledger, spendable: 200, pending: 100),
      account: _ledger,
    );
    expect(offer(), isNull);
    expect(
      container.read(unmovablePoolBalanceProvider(_crossing)),
      BigInt.from(300),
    );

    await launch(_state(spendable: 300));
    expect(container.read(unmovablePoolBalanceProvider(_crossing)), isNull);
  });
}

class _Service extends Fake implements PoolMigrationService {
  bool worthMoving = true;
  int worth = 300;
  int reads = 0;

  /// What the key switches that are left move, after those that are [done].
  List<int> keySwitches = [];
  int done = 0;
  bool confirming = false;

  /// One batch of the whole balance, for a fee of 4.
  @override
  Future<PoolMigrationPlan> readPlan(
    String accountUuid,
    PoolCrossing crossing,
  ) async {
    reads++;
    rust_pool.PoolMigrationBatch batch(int value) =>
        rust_pool.PoolMigrationBatch(
          inputZatoshi: BigInt.from(value),
          feeZatoshi: BigInt.from(4),
          noteCount: 1,
          needsNoteRecovery: false,
          publicZatoshi: BigInt.zero,
        );
    if (crossing.switchesKeys && keySwitches.isNotEmpty) {
      return PoolMigrationPlan.nextKeySwitch(
        crossing: crossing,
        accountUuid: accountUuid,
        all: [for (final value in keySwitches) batch(value)],
        done: done,
        confirming: confirming,
      );
    }
    return PoolMigrationPlan(
      crossing: crossing,
      accountUuid: accountUuid,
      batches: [if (worthMoving) batch(accountUuid == _other ? 70 : worth)],
    );
  }
}

class _Accounts extends AccountNotifier {
  void select(String uuid) =>
      state = AsyncData(state.requireValue.copyWith(activeAccountUuid: uuid));
}

SyncState _state({
  String account = _software,
  int spendable = 0,
  int pending = 0,
  bool syncing = false,
  bool complete = true,
  bool known = true,
  List<rust_sync.TransactionInfo> transactions = const [],
  rust_sync.OldKeysBalance? oldKeys,
}) => SyncState(
  oldKeys: oldKeys,
  accountUuid: account,
  hasAccountScopedData: true,
  isSyncing: syncing,
  isSyncComplete: complete,
  startedFromCompletedSync: known,
  scannedHeight: 100,
  chainTipHeight: 100,
  saplingBalance: BigInt.from(spendable),
  saplingPendingBalance: BigInt.from(pending),
  recentTransactions: transactions,
);

// A broadcast names a transaction in the opposite byte order of the history.
final _refusedAsSent = '${'00' * 31}ab';
final _refusedInHistory = 'ab${'00' * 31}';
final _retryInHistory = 'cd${'00' * 31}';

rust_sync.TransactionInfo _move({
  required int minedHeight,
  bool expired = false,
  String kind = 'migration',
  String source = 'sapling',
  String txid = 'ab',
  int amount = 296,
}) => rust_sync.TransactionInfo(
  txidHex: txid,
  minedHeight: BigInt.from(minedHeight),
  expiredUnmined: expired,
  accountBalanceDelta: 0,
  fee: BigInt.from(4),
  feeState: rust_sync.TransactionFeeState.known,
  detailsComplete: true,
  provisional: false,
  awaitsPrivateCheck: false,
  amountIncludesFee: false,
  blockTime: BigInt.zero,
  isTransparent: false,
  txKind: kind,
  displayAmount: BigInt.from(amount),
  displayPool: 'ironwood',
  migrationSourcePool: source,
  createdTime: BigInt.zero,
);

AppBootstrapState _bootstrap(String account) => AppBootstrapState(
  initialLocation: '/home',
  initialAccountState: AccountState(
    accounts: const [
      AccountInfo(uuid: _software, name: 'One', order: 0),
      AccountInfo(uuid: _other, name: 'Two', order: 1),
      AccountInfo(
        uuid: _vault,
        name: 'Vault',
        order: 3,
        isHardware: true,
        hardwareSignerKind: HardwareSignerKind.vault,
        zip32AccountIndex: 0,
      ),
      AccountInfo(
        uuid: _ledger,
        name: 'Ledger',
        order: 2,
        isHardware: true,
        hardwareSignerKind: HardwareSignerKind.ledger,
      ),
      AccountInfo(
        uuid: _keystone,
        name: 'Keystone',
        order: 3,
        isHardware: true,
        hardwareSignerKind: HardwareSignerKind.keystone,
      ),
    ],
    activeAccountUuid: account,
  ),
  initialSyncSnapshot: AppSyncSnapshot.empty,
  network: 'main',
  rpcEndpointConfig: const RpcEndpointConfig(
    networkName: 'main',
    lightwalletdUrl: 'https://zec.example:443',
    presetId: kCustomRpcEndpointPresetId,
  ),
  themeMode: ThemeMode.system,
  privacyModeEnabled: false,
  isPasswordConfigured: true,
  isUnlocked: true,
  passwordRotationRecoveryFailed: false,
);
