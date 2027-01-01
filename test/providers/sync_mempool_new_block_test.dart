import 'dart:async';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zcash_wallet/src/app_bootstrap.dart';
import 'package:zcash_wallet/src/core/config/rpc_endpoint_config.dart';
import 'package:zcash_wallet/src/providers/account_provider.dart';
import 'package:zcash_wallet/src/providers/chain_upgrade_provider.dart';
import 'package:zcash_wallet/src/providers/enhance_pir_provider.dart';
import 'package:zcash_wallet/src/providers/pending_activity_evidence_provider.dart';
import 'package:zcash_wallet/src/providers/rpc_endpoint_failover_provider.dart';
import 'package:zcash_wallet/src/providers/sync_provider.dart';
import 'package:zcash_wallet/src/rust/api/sync.dart' as rust_sync;
import 'package:zcash_wallet/src/rust/frb_generated.dart';

const _accountUuid = 'account-1';

/// Rust with a mempool observer the test drives: each start returns the same
/// stream, on which the test pushes the observer's events.
class _Api extends RustLibApi {
  bool running = false;
  final syncs = <StreamController<rust_sync.ApiSyncProgressEvent>>[];
  var mempool = StreamController<rust_sync.ApiMempoolTxEvent>.broadcast();

  @override
  bool crateApiSyncIsSyncRunning() => running;

  @override
  bool crateApiSyncIsSyncCancelRequested() => false;

  @override
  bool crateApiSyncIsMempoolObserverRunning() => false;

  @override
  void crateApiSyncSetActiveSyncAccount({String? accountUuid}) {}

  @override
  void crateApiSyncSetSyncMode({required int mode}) {}

  @override
  void crateApiSyncCancelFullSync() {}

  @override
  void crateApiSyncStopMempoolObserver() {}

  @override
  Stream<rust_sync.ApiMempoolTxEvent> crateApiSyncStartMempoolObserver({
    required String dbPath,
    required String network,
    required String lightwalletdUrl,
  }) => mempool.stream;

  @override
  Stream<rust_sync.ApiSyncProgressEvent> crateApiSyncStartFullSync({
    required String dbPath,
    required String lightwalletdUrl,
    required String network,
    required int mode,
  }) {
    running = true;
    final controller = StreamController<rust_sync.ApiSyncProgressEvent>();
    syncs.add(controller);
    return controller.stream;
  }

  @override
  Future<rust_sync.WalletBalance> crateApiSyncGetBalance({
    required String dbPath,
    required String network,
    required String accountUuid,
  }) async => rust_sync.WalletBalance(
    availability: rust_sync.WalletBalanceAvailability.available,
    transparentAuthority: rust_sync.TransparentBalanceAuthority.current,
    transparentPrivate: false,
    transparent: BigInt.zero,
    sapling: BigInt.zero,
    orchard: BigInt.one,
    ironwood: BigInt.zero,
    transparentLocked: BigInt.zero,
    saplingLocked: BigInt.zero,
    orchardLocked: BigInt.zero,
    ironwoodLocked: BigInt.zero,
    transparentPending: BigInt.zero,
    saplingPending: BigInt.zero,
    orchardPending: BigInt.zero,
    ironwoodPending: BigInt.zero,
    changePendingConfirmation: BigInt.zero,
    pendingSpendable: const [],
    pendingSpendableTipHeight: 0,
    valuePendingSpendability: BigInt.zero,
    uneconomicValue: BigInt.zero,
    spendable: BigInt.one,
    locked: BigInt.zero,
    total: BigInt.one,
  );

  @override
  Future<List<rust_sync.TransactionInfo>> crateApiSyncGetTransactionHistory({
    required String dbPath,
    required String network,
    int? limit,
    required String accountUuid,
  }) async => const [];

  /// Ends the sync that holds the guard: Rust releases it, then the stream
  /// closes.
  Future<void> finish(int index) async {
    running = false;
    await syncs[index].close();
  }

  void observedTip(int height) => mempool.add(
    rust_sync.ApiMempoolTxEvent(
      txidHex: '',
      accountUuids: const [],
      matched: false,
      newBlock: false,
      observedTipHeight: height,
    ),
  );

  void newBlock() => mempool.add(
    const rust_sync.ApiMempoolTxEvent(
      txidHex: '',
      accountUuids: [],
      matched: false,
      newBlock: true,
    ),
  );

  /// Outstanding private recovery queries the status read reports.
  int recoveryQueries = 0;
  int? retryDelay;

  @override
  int? crateApiSyncTransparentRecoveryRetryDelayMs({required String dbPath}) =>
      retryDelay;

  @override
  Future<rust_sync.EnhanceRecoveryStatus> crateApiSyncGetEnhanceRecoveryStatus({
    required String dbPath,
    required String network,
  }) async => rust_sync.EnhanceRecoveryStatus(
    queries: recoveryQueries,
    rediscovery: 0,
    suspended: 0,
    status: 0,
    transparentRetryDue: retryDelay == 0,
    serviceState: '',
  );

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Account extends AccountNotifier {
  @override
  AccountState build() => const AccountState(
    accounts: [AccountInfo(uuid: _accountUuid, name: 'Account 1', order: 0)],
    activeAccountUuid: _accountUuid,
  );
}

/// The served tip, counting how often the app asks for it.
class _Tip extends RpcEndpointFailoverNotifier {
  static int height = 100;
  static int checks = 0;

  @override
  RpcEndpointFailoverState build() => RpcEndpointFailoverState(
    primary: defaultRpcEndpointConfig('main'),
    current: defaultRpcEndpointConfig('main'),
    fallbackCandidates: const [],
  );

  void changeEndpoint() {
    state = state.copyWith(
      current: state.current.copyWith(lightwalletdUrl: 'https://other.invalid'),
    );
  }

  @override
  Future<BigInt> getLatestBlockHeight() async {
    checks++;
    return BigInt.from(height);
  }
}

class _Upgrade extends ChainUpgradeStatusNotifier {
  /// When set, a tip check waits here after reading the tip.
  static Completer<void>? hold;

  @override
  Future<ChainUpgradeStatusState> build() async =>
      ChainUpgradeStatusState.cachedActive(defaultRpcEndpointConfig('main'));

  @override
  Future<void> refreshAtTip(BigInt tipHeight) async {
    final wait = hold;
    if (wait != null) await wait.future;
  }
}

class _NoPrivateQueries extends EnhancePirNotifier {
  @override
  bool build() => false;
}

class _PrivateQueries extends EnhancePirNotifier {
  @override
  bool build() => true;
}

class _Sync extends SyncNotifier {
  _Sync()
    : super(
        walletDbPathResolver: () async => 'wallet.db',
        excludeCompanionsFromBackup: (_) async {},
      );

  @override
  Future<SyncState> build() async => SyncState(
    accountUuid: _accountUuid,
    hasAccountScopedData: true,
    isSyncComplete: true,
    scannedHeight: 100,
    chainTipHeight: 100,
  );
}

rust_sync.ApiSyncProgressEvent _complete([int height = 100]) =>
    rust_sync.ApiSyncProgressEvent(
      kind: rust_sync.ApiSyncEventKind.completed,
      scannedHeight: BigInt.from(height),
      chainTipHeight: BigInt.from(height),
      percentage: 1,
      displayTargetPercentage: 1,
      displayTargetBlocks: BigInt.zero,
      isSyncing: false,
      hasNewTx: false,
      phaseCompletedUnits: BigInt.zero,
      phaseTotalUnits: BigInt.zero,
      phase: '',
      syncJobId: '',
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final api = _Api();
  late _Tip endpoints;
  late ProviderContainer container;
  setUpAll(() => RustLib.initMock(api: api));
  tearDownAll(RustLib.dispose);
  setUp(() {
    api.running = false;
    api.syncs.clear();
    api.mempool = StreamController<rust_sync.ApiMempoolTxEvent>.broadcast();
    _Tip.height = 100;
    _Tip.checks = 0;
    _Upgrade.hold = null;
    api.recoveryQueries = 0;
    api.retryDelay = null;
  });

  /// A notifier whose first sync is running, with the mempool observer up.
  /// The poll timer is stopped, so only the observer can trigger a check.
  Future<_Sync> syncing({bool privateQueries = false}) async {
    final sync = _Sync();
    container = ProviderContainer(
      overrides: [
        appBootstrapProvider.overrideWithValue(AppBootstrapState.empty),
        accountProvider.overrideWith(_Account.new),
        rpcEndpointFailoverProvider.overrideWith(() => endpoints = _Tip()),
        chainUpgradeStatusProvider.overrideWith(_Upgrade.new),
        enhancePirProvider.overrideWith(
          privateQueries ? _PrivateQueries.new : _NoPrivateQueries.new,
        ),
        syncProvider.overrideWith(() => sync),
      ],
    );
    addTearDown(() {
      sync.stopTipChecksForTesting();
      container.dispose();
    });
    container.listen(syncProvider, (_, _) {});
    await container.read(syncProvider.future);
    sync.stopTipChecksForTesting();
    sync.startSync();
    await pumpEventQueue();
    expect(api.syncs, hasLength(1));
    return sync;
  }

  /// Completes and ends sync [index]; its end restarts the poll, which the
  /// test stops again.
  Future<void> completeSync(_Sync sync, int index, [int height = 100]) async {
    api.syncs[index].add(_complete(height));
    await pumpEventQueue();
    sync.stopTipChecksForTesting();
    await api.finish(index);
    await pumpEventQueue();
    sync.stopTipChecksForTesting();
  }

  /// The first sync has completed and ended; the observer keeps running.
  Future<_Sync> idle({bool privateQueries = false}) async {
    final sync = await syncing(privateQueries: privateQueries);
    await completeSync(sync, 0);
    _Tip.checks = 0;
    return sync;
  }

  _Sync waitingForRetry(FakeAsync time, {int delay = 3400}) {
    late _Sync sync;
    unawaited(syncing(privateQueries: true).then((value) => sync = value));
    time.elapse(Duration.zero);
    api.syncs.first.add(_complete());
    time.elapse(Duration.zero);
    sync.stopTipChecksForTesting();
    _Tip.checks = 0;
    api.retryDelay = delay;
    unawaited(api.finish(0));
    time.elapse(Duration.zero);
    return sync;
  }

  test('a transparent retry wakes at its deadline after the guard closes', () {
    fakeAsync((time) {
      waitingForRetry(time);
      time.elapse(const Duration(milliseconds: 3399));
      expect(_Tip.checks, 0);
      api.retryDelay = 0;
      time.elapse(const Duration(milliseconds: 1));
      expect(api.syncs, hasLength(2));
    });
  });

  test('resume restores a cancelled timer for a future deadline', () {
    fakeAsync((time) {
      final sync = waitingForRetry(time);
      sync.stopTipChecksForTesting();
      time.elapse(const Duration(milliseconds: 2400));
      api.retryDelay = 1000;
      sync.handleAppResumeForTesting();
      time.elapse(Duration.zero);
      expect(api.syncs, hasLength(1));
      api.retryDelay = 0;
      time.elapse(const Duration(seconds: 1));
      expect(api.syncs, hasLength(2));
    });
  });

  test('a cleared or extended deadline does not issue a premature RPC', () {
    fakeAsync((time) {
      waitingForRetry(time);
      api.retryDelay = 500;
      time.elapse(const Duration(milliseconds: 3400));
      expect(_Tip.checks, 0);
      api.retryDelay = null;
      time.elapse(const Duration(milliseconds: 500));
      expect(_Tip.checks, 0);
    });
  });

  test('a repeatedly overdue wait cannot chain zero-delay syncs', () {
    fakeAsync((time) {
      waitingForRetry(time, delay: 0);
      expect(api.syncs, hasLength(2));
      api.syncs.last.add(_complete());
      time.elapse(Duration.zero);
      unawaited(api.finish(1));
      time.elapse(Duration.zero);
      expect(api.syncs, hasLength(2));
      time.elapse(const Duration(seconds: 10));
      expect(api.syncs, hasLength(3), reason: 'normal polling remains active');
    });
  });

  test('a new block from the mempool observer checks the tip at once and '
      'syncs to it', () async {
    await idle();
    _Tip.height = 101;

    api.newBlock();
    await pumpEventQueue();

    expect(api.syncs, hasLength(2), reason: 'the new tip started a sync');
    expect(_Tip.checks, 2, reason: "the check, then the sync's preflight");
  });

  test(
    'a higher reconnect tip bypasses the EOF throttle and uses only sync preflight',
    () async {
      await idle();
      api.newBlock();
      await pumpEventQueue();
      expect(_Tip.checks, 1);

      _Tip.height = 102;
      api.newBlock();
      api.observedTip(102);
      await pumpEventQueue();
      expect(api.syncs, hasLength(2));
      expect(_Tip.checks, 2);

      api.syncs[1].add(_complete(102));
      await pumpEventQueue();
      await api.finish(1);
      api.observedTip(102);
      api.observedTip(101);
      await pumpEventQueue();
      expect(api.syncs, hasLength(2));
      expect(_Tip.checks, 2);
    },
  );

  test(
    'reconnect hints during a sync coalesce and a run that caught up is not restarted',
    () async {
      await syncing();
      _Tip.height = 102;
      api.observedTip(101);
      api.observedTip(102);
      await pumpEventQueue();
      expect(api.syncs, hasLength(1));

      api.syncs[0].add(_complete(102));
      await pumpEventQueue();
      await api.finish(0);
      await pumpEventQueue();
      expect(api.syncs, hasLength(1));
      expect(_Tip.checks, 2, reason: 'preflight and one deferred tip check');
    },
  );

  test('a reconnect hint from a replaced endpoint is ignored', () async {
    await idle();
    endpoints.changeEndpoint();
    api.observedTip(101);
    await pumpEventQueue();
    expect(api.syncs, hasLength(1));
    expect(_Tip.checks, 0);
  });

  test('a reconnect tip starts the recovery restart schedule over', () async {
    final sync = await idle(privateQueries: true);
    api.recoveryQueries = 1;
    // At an unchanged tip, outstanding recovery restarts once, then backs off.
    await sync.checkTipForTesting();
    await pumpEventQueue();
    expect(api.syncs, hasLength(2));
    await completeSync(sync, 1);
    await sync.checkTipForTesting();
    await pumpEventQueue();
    expect(api.syncs, hasLength(2), reason: 'the backoff holds');

    _Tip.height = 101;
    api.observedTip(101);
    await pumpEventQueue();
    expect(api.syncs, hasLength(3));
    expect(container.read(pendingActivityEvidenceProvider).checkedTip, 101);
    await completeSync(sync, 2, 101);

    await sync.checkTipForTesting();
    await pumpEventQueue();
    expect(
      api.syncs,
      hasLength(4),
      reason: 'the new tip reset the backoff, as a polled one does',
    );
  });

  test(
    'several advances during a scan schedule one follow-up if still behind',
    () async {
      await syncing();
      _Tip.height = 103;
      api.observedTip(102);
      api.observedTip(103);
      await pumpEventQueue();
      api.syncs[0].add(_complete(101));
      await pumpEventQueue();
      await api.finish(0);
      await pumpEventQueue();
      expect(api.syncs, hasLength(2));
    },
  );

  test('a burst of new-block events checks the tip once', () async {
    await idle();

    api.newBlock();
    api.newBlock();
    api.newBlock();
    await pumpEventQueue();

    expect(_Tip.checks, 1);
    expect(api.syncs, hasLength(1), reason: 'the tip did not move');
  });

  test('a new block during a sync is checked as soon as the sync '
      'completes', () async {
    await syncing();
    _Tip.height = 101;
    _Tip.checks = 0; // the sync's own preflight

    api.newBlock();
    await pumpEventQueue();
    expect(_Tip.checks, 0, reason: 'a running sync defers the check');

    api.syncs[0].add(_complete());
    await pumpEventQueue();
    expect(_Tip.checks, 1);
  });

  test('a new block during a tip check is checked again when that check '
      'ends', () async {
    final sync = await idle();
    // A poll's check reads the old tip and is still finishing when the block
    // lands.
    final hold = Completer<void>();
    _Upgrade.hold = hold;
    final check = sync.checkTipForTesting();
    await pumpEventQueue();
    expect(_Tip.checks, 1);
    _Upgrade.hold = null;
    _Tip.height = 101;

    api.newBlock();
    await pumpEventQueue();
    expect(_Tip.checks, 1, reason: 'the check in flight defers the new one');

    hold.complete();
    await check;
    await pumpEventQueue();
    expect(
      _Tip.checks,
      3,
      reason:
          "the held check, the new block's check, then the sync's preflight",
    );
    expect(api.syncs, hasLength(2), reason: 'the new tip started a sync');
  });
}
