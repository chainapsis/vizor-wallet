import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zcash_wallet/src/core/config/rpc_endpoint_config.dart';
import 'package:zcash_wallet/src/features/home/providers/nu9_preparation_provider.dart';
import 'package:zcash_wallet/src/features/home/services/nu9_preparation_dismissal.dart';
import 'package:zcash_wallet/src/features/send/services/note_consolidation_service.dart';
import 'package:zcash_wallet/src/providers/account_provider.dart';
import 'package:zcash_wallet/src/providers/app_security_provider.dart';
import 'package:zcash_wallet/src/providers/chain_upgrade_provider.dart';
import 'package:zcash_wallet/src/providers/network_upgrade_window_provider.dart';
import 'package:zcash_wallet/src/providers/post_quantum_activation_provider.dart';
import 'package:zcash_wallet/src/providers/rpc_endpoint_failover_provider.dart';
import 'package:zcash_wallet/src/providers/sync_provider.dart';
import 'package:zcash_wallet/src/rust/api/sync.dart' as rust_sync;
import 'package:zcash_wallet/src/rust/api/wallet.dart' show ChainUpgradeStatus;

import '../../fakes/fake_sync_notifier.dart';

class _Account extends AccountNotifier {
  _Account(this.signer, this.index);

  final int? index;

  final HardwareSignerKind? signer;

  @override
  AccountState build() => AccountState(
    accounts: [
      AccountInfo(
        uuid: 'one',
        name: 'One',
        order: 0,
        isHardware: signer != null,
        hardwareSignerKind: signer,
        zip32AccountIndex: index,
      ),
    ],
    activeAccountUuid: 'one',
  );
}

class _Security extends AppSecurityNotifier {
  @override
  AppSecurityState build() =>
      const AppSecurityState(isPasswordConfigured: true, isUnlocked: true);
  @override
  void lock() => state = state.copyWith(isUnlocked: false);
}

class _Endpoint extends RpcEndpointFailoverNotifier {
  @override
  RpcEndpointFailoverState build() {
    final endpoint = defaultRpcEndpointConfig('main');
    return RpcEndpointFailoverState(
      primary: endpoint,
      current: endpoint,
      fallbackCandidates: const [],
    );
  }
}

class _Quote extends Fake implements Nu9PreparationQuote {}

class _Pending extends Fake implements rust_sync.TransactionInfo {
  @override
  String get txKind => 'consolidation';
  @override
  bool get expiredUnmined => false;
  @override
  BigInt get minedHeight => BigInt.zero;
}

class _Service extends Fake implements NoteConsolidationService {
  final calls = <String>[];
  final requested = Completer<void>();
  Future<Nu9PreparationQuote?>? response;

  @override
  Future<Nu9PreparationQuote?> loadNu9Preparation({
    required String accountUuid,
  }) {
    calls.add(accountUuid);
    if (!requested.isCompleted) requested.complete();
    return response ?? Future.value(_Quote());
  }
}

SyncState _synced({String uuid = 'one', bool pending = false}) => SyncState(
  accountUuid: uuid,
  hasBalanceData: true,
  isSyncComplete: true,
  scannedHeight: 100,
  chainTipHeight: 100,
  ironwoodBalance: BigInt.from(123456),
  recentTransactions: [if (pending) _Pending()],
);

ChainUpgradeStatus _status({
  String name = '',
  String branch = 'nu8',
  int height = 0,
  int tip = 100,
  bool matches = true,
}) => ChainUpgradeStatus(
  network: 'main',
  lightwalletdChainName: 'main',
  tipHeight: BigInt.from(tip),
  lightwalletdReportedHeight: BigInt.from(tip),
  lightwalletdEstimatedHeight: BigInt.from(tip),
  lightwalletdConsensusBranchId: branch,
  lightwalletdUpgradeName: name,
  lightwalletdUpgradeHeight: BigInt.from(height),
  ironwoodActiveAtTip: true,
  endpointMatchesNetwork: matches,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _Service service;
  late _Security security;
  late FakeSyncNotifier sync;
  late ChainUpgradeStatus server;
  late int requests;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    server = _status();
    service = _Service();
    security = _Security();
    sync = FakeSyncNotifier(_synced());
    requests = 0;
  });

  Future<ProviderContainer> wallet({
    HardwareSignerKind? signer = HardwareSignerKind.keystone,
    bool hold = false,
    int? activation,
    DateTime Function()? clock,
    int? index = 0,
  }) async {
    final container = ProviderContainer.test(
      overrides: [
        if (clock != null) nu9ReminderClockProvider.overrideWithValue(clock),
        accountProvider.overrideWith(() => _Account(signer, index)),
        appSecurityProvider.overrideWith(() => security),
        rpcEndpointFailoverProvider.overrideWith(_Endpoint.new),
        syncProvider.overrideWith(() => sync),
        noteConsolidationServiceProvider.overrideWithValue(service),
        postQuantumScheduleProvider.overrideWithValue(activation),
        networkUpgradeWindowProvider.overrideWithValue(
          NetworkUpgradeWindowState(holdsTransactions: hold),
        ),
        chainUpgradeStatusGetterProvider.overrideWithValue(({
          required lightwalletdUrl,
          required network,
        }) async {
          requests++;
          return server;
        }),
        nu8PreparationWindowCheckProvider.overrideWithValue(
          ({
            required network,
            required tipHeight,
            required consensusBranchId,
            required upgradeHeight,
          }) =>
              consensusBranchId == 'nu8' &&
              upgradeHeight != tipHeight + BigInt.one,
        ),
      ],
    );
    await container.read(syncProvider.future);
    container.listen(nu9PreparationReminderProvider, (_, _) {});
    return container;
  }

  test(
    'software asks the server even without one-time notes to combine',
    () async {
      service.response = Future.value();
      final container = await wallet(signer: null);
      expect(
        await container.read(nu9PreparationReminderProvider.future),
        isNull,
      );
      expect(service.calls, ['one']);
      expect(requests, 1);
    },
  );

  for (final signer in [
    null,
    HardwareSignerKind.keystone,
    HardwareSignerKind.ledger,
    HardwareSignerKind.vault,
  ]) {
    test('offers a local quote for $signer without starting a sync', () async {
      final container = await wallet(signer: signer);
      final result = await container.read(
        nu9PreparationReminderProvider.future,
      );
      expect(result?.accountUuid, 'one');
      expect(service.calls, ['one']);
      expect(sync.startSyncs, 0);
      expect(requests, 1);
    });
  }

  for (final index in [null, 1]) {
    test(
      'unusable Vault profile (index $index) never offers preparation',
      () async {
        final container = await wallet(
          signer: HardwareSignerKind.vault,
          index: index,
        );
        expect(
          await container.read(nu9PreparationReminderProvider.future),
          isNull,
        );
        expect(requests, 0);
        expect(service.calls, isEmpty);
      },
    );
  }

  test('unsupported hardware never reaches the endpoint', () async {
    final container = await wallet(signer: HardwareSignerKind.unavailable);
    expect(await container.read(nu9PreparationReminderProvider.future), isNull);
    expect(requests, 0);
  });

  test('an observed branch change discards a prior recommendation', () async {
    final container = await wallet();
    expect(
      await container.read(nu9PreparationReminderProvider.future),
      isNotNull,
    );
    server = _status(branch: 'nu9');
    container.invalidate(nu9PreparationWindowProvider);
    expect(container.read(nu9PreparationReminderProvider).isLoading, isTrue);
    expect(await container.read(nu9PreparationReminderProvider.future), isNull);
    expect(service.calls, ['one']);
  });

  test('no request before a scheduled NU8 activation', () async {
    final container = await wallet(activation: 101);
    expect(await container.read(nu9PreparationReminderProvider.future), isNull);
    expect(requests, 0);
  });

  test('NU9 stops polling until a rewind below its activation', () async {
    server = _status(branch: 'nu9', name: 'NU9', height: 100);
    final container = await wallet();
    expect(await container.read(nu9PreparationReminderProvider.future), isNull);
    sync.emit(_synced().copyWith(scannedHeight: 101, chainTipHeight: 101));
    expect(await container.read(nu9PreparationReminderProvider.future), isNull);
    expect(requests, 1);
    server = _status(tip: 99);
    sync.emit(_synced().copyWith(scannedHeight: 99, chainTipHeight: 99));
    expect(
      await container.read(nu9PreparationReminderProvider.future),
      isNotNull,
    );
    expect(requests, 2);
  });

  test(
    'simultaneous checks share one request but review fetches again',
    () async {
      final container = await wallet();
      final get = container.read(liveChainUpgradeGetterProvider);
      final endpoint = defaultRpcEndpointConfig(
        'main',
      ).normalizedLightwalletdUrl;
      final one = get(lightwalletdUrl: endpoint, network: 'main');
      final two = get(lightwalletdUrl: endpoint, network: 'main');
      expect(identical(one, two), isTrue);
      expect(requests, 1);
      await Future.wait([
        one,
        two,
        container.read(nu9PreparationReminderProvider.future),
      ]);
      final previous = requests;
      expect(
        await container.refresh(nu9PreparationWindowProvider.future),
        isTrue,
      );
      expect(requests, previous + 1);
    },
  );

  test('transaction holds prevent public requests', () async {
    final container = await wallet(hold: true);
    expect(await container.read(nu9PreparationReminderProvider.future), isNull);
    expect(requests, 0);
  });

  test(
    'only a matching NU8 branch at the current tip permits a quote',
    () async {
      server = _status(branch: 'unknown');
      final container = await wallet();
      for (final status in [
        server,
        _status(matches: false),
        _status(tip: 99),
        _status(tip: 101),
        _status(name: 'NU9', height: 101),
        _status(name: 'NU9', height: 100),
        _status(branch: 'nu9'),
      ]) {
        server = status;
        container.invalidate(nu9PreparationWindowProvider);
        expect(
          await container.read(nu9PreparationReminderProvider.future),
          isNull,
        );
      }
      expect(service.calls, isEmpty);
      server = _status(name: 'NU9', height: 200);
      container.invalidate(nu9PreparationWindowProvider);
      expect(
        await container.read(nu9PreparationReminderProvider.future),
        isNotNull,
      );
    },
  );

  test('ineligible wallets do not start public requests', () async {
    sync = FakeSyncNotifier(_synced(uuid: 'another'));
    final container = await wallet();
    expect(await container.read(nu9PreparationReminderProvider.future), isNull);
    sync.emit(_synced(pending: true));
    expect(await container.read(nu9PreparationReminderProvider.future), isNull);
    sync.emit(_synced().copyWith(isSyncing: true));
    expect(await container.read(nu9PreparationReminderProvider.future), isNull);
    security.lock();
    sync.emit(_synced());
    expect(await container.read(nu9PreparationReminderProvider.future), isNull);
    expect(requests, 0);
  });

  test('drops an outstanding quote when locking', () async {
    final pending = Completer<Nu9PreparationQuote?>();
    service.response = pending.future;
    final container = await wallet();
    await service.requested.future;
    expect(service.calls, ['one']);
    security.lock();
    pending.complete(_Quote());
    expect(await container.read(nu9PreparationReminderProvider.future), isNull);
  });

  test(
    'null recommendation hides, dismissal is account and network scoped',
    () async {
      service.response = Future.value(null);
      final container = await wallet();
      expect(
        await container.read(nu9PreparationReminderProvider.future),
        isNull,
      );
      service.response = null;
      final reminder = await container.refresh(
        nu9PreparationReminderProvider.future,
      );
      await reminder!.dismissal.dismiss();
      expect(
        await container.refresh(nu9PreparationReminderProvider.future),
        isNull,
      );
      final other = Nu9PreparationDismissal('test', 'one');
      expect(await other.isDismissed(), isFalse);
      expect(
        await Nu9PreparationDismissal('main', 'two').isDismissed(),
        isFalse,
      );
      await other.dismiss();
      await Nu9PreparationDismissal('main', 'one').clear();
      expect(await reminder.dismissal.isDismissed(), isFalse);
      expect(await other.isDismissed(), isTrue);
      await Nu9PreparationDismissal.clearAll();
      expect(await other.isDismissed(), isFalse);
    },
  );
  testWidgets(
    'NU9 snooze skips quotes for 72 hours then checks eligibility again',
    (tester) async {
      final clock = tester.binding.clock.now;
      final dismissal = Nu9PreparationDismissal('main', 'one', now: clock);
      await dismissal.dismiss();
      final container = await wallet(clock: clock);
      expect(
        await container.read(nu9PreparationReminderProvider.future),
        isNull,
      );
      await tester.pump(const Duration(hours: 71, minutes: 59, seconds: 59));
      expect(service.calls, isEmpty);
      expect(requests, 0);
      await tester.pump(const Duration(seconds: 1));
      expect(
        await container.read(nu9PreparationReminderProvider.future),
        isNotNull,
      );
      expect(service.calls, hasLength(1));
      await dismissal.dismiss();
      expect(
        await container.refresh(nu9PreparationReminderProvider.future),
        isNull,
      );
      service.response = Future.value(null);
      await tester.pump(const Duration(hours: 72));
      expect(
        await container.read(nu9PreparationReminderProvider.future),
        isNull,
      );
      expect(service.calls, hasLength(2));
      container.dispose();
    },
  );

  test('legacy NU9 dismissal migrates once to a 72-hour deadline', () async {
    var now = DateTime.utc(2026);
    final dismissal = Nu9PreparationDismissal('main', 'one', now: () => now);
    await dismissal.dismiss();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(prefs.getKeys().single, true);
    expect(await dismissal.isDismissed(), isTrue);
    now = now.add(const Duration(hours: 71));
    expect(await dismissal.remaining(), const Duration(hours: 1));
    now = now.add(const Duration(hours: 1));
    expect(await dismissal.isDismissed(), isFalse);
  });
}
