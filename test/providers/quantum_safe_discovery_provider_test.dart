import 'package:zcash_wallet/src/app_bootstrap.dart';
import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

// ignore: depend_on_referenced_packages
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
// ignore: depend_on_referenced_packages
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zcash_wallet/src/core/config/rpc_endpoint_config.dart';
import 'package:zcash_wallet/src/core/storage/app_secure_store.dart';
import 'package:zcash_wallet/src/features/send/services/quantum_safe_operation_lifecycle.dart';
import 'package:zcash_wallet/src/providers/account_provider.dart';
import 'package:zcash_wallet/src/providers/app_security_provider.dart';
import 'package:zcash_wallet/src/providers/quantum_safe_discovery_provider.dart';
import 'package:zcash_wallet/src/providers/receive_address_provider.dart';
import 'package:zcash_wallet/src/providers/sync_provider.dart';
import '../fakes/fake_sync_notifier.dart';
import 'package:zcash_wallet/src/providers/rpc_endpoint_failover_provider.dart';
import 'package:zcash_wallet/src/providers/rpc_endpoint_provider.dart';
import 'package:zcash_wallet/src/rust/api/wallet.dart' show BonsaiReceiveAddress;
import 'package:zcash_wallet/src/rust/frb_generated.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final api = _Api();
  late Directory support;
  late ProviderContainer c;
  final originalPaths = PathProviderPlatform.instance;
  setUpAll(() => RustLib.initMock(api: api));
  tearDownAll(RustLib.dispose);
  setUp(() async {
    api.reset();
    FlutterSecureStorage.setMockInitialValues({
      kWalletDbNameKey: 'discovery.db',
    });
    support = Directory.systemTemp.createTempSync('vizor-pq-discovery-');
    PathProviderPlatform.instance = _Paths(support.path);
    c = ProviderContainer(
      overrides: [
        appBootstrapProvider.overrideWithValue(AppBootstrapState.empty),
        syncProvider.overrideWith(
          () => FakeSyncNotifier(SyncState(accountUuid: 'a')),
        ),
        quantumSafeWalletDbPathProvider.overrideWithValue(
          () async => '${support.path}/qa.db',
        ),
        accountProvider.overrideWith(_Accounts.new),
        appSecurityProvider.overrideWith(_Security.new),
        rpcEndpointProvider.overrideWith(_Endpoint.new),
        rpcEndpointFailoverProvider.overrideWith(_Failover.new),
      ],
    );
    await c.read(accountProvider.future);
  });
  tearDown(() async {
    c.dispose();
    AppSecureStore.instance.clearSessionPassword();
    await support.delete(recursive: true);
    PathProviderPlatform.instance = originalPaths;
  });

  test(
    'Receive and concurrent discovery share one complete provisioning pass',
    () async {
      api.gate = Completer<bool>();
      final service = c.read(quantumSafeDiscoveryProvider);
      final first = service.refresh('a');
      final receive = c
          .read(receiveAddressServiceProvider)
          .loadBonsaiReceiveAddress('a');
      await Future.any([
        api.started.future.timeout(const Duration(seconds: 3)),
        first.then(
          (_) => throw StateError('Discovery returned before native call'),
        ),
      ]);
      expect(api.calls, 1);
      api.gate!.complete(false);
      await first;
      expect(await receive, 'turegtest-disposable');
      expect(api.calls, 2);
      expect(api.secretCalls, 1);
      expect(api.addressCalls, 1);
      // An independent later refresh must not reuse a completed future.
      await service.refresh('a');
      expect(api.calls, 3);
    },
  );

  test(
    'cached Receive returns while discovery is blocked without issuing',
    () async {
      api.cachedAddress = 'cached-a';
      api.gate = Completer<bool>();
      final discovery = c.read(quantumSafeDiscoveryProvider).refresh('a');
      await api.started.future;
      expect(
        await c
            .read(receiveAddressServiceProvider)
            .loadBonsaiReceiveAddress('a'),
        'cached-a',
      );
      expect(api.addressCalls, 0);
      expect(api.secretCalls, 0);
      api.gate!.complete(true);
      await discovery;
    },
  );

  test(
    'receive provider retains during sync and reacts to discovery and lock',
    () async {
      api.cachedAddress = 'cached-a';
      final provider = bonsaiReceiveAddressProvider('a');
      final subscription = c.listen(provider, (_, _) {});
      addTearDown(subscription.close);
      await Future<void>.delayed(Duration.zero);
      expect(c.read(provider).value, 'cached-a');
      (c.read(syncProvider.notifier) as FakeSyncNotifier).emit(
        SyncState(accountUuid: 'a', isSyncing: true),
      );
      await Future<void>.delayed(Duration.zero);
      expect(c.read(provider).value, 'cached-a');
      api.cachedAddress = 'rotated-a';
      c.read(quantumSafeDiscoveryRevisionProvider.notifier).updated();
      await Future<void>.delayed(Duration.zero);
      expect(c.read(provider).value, 'rotated-a');
      expect(api.calls, 0);
      expect(api.addressCalls, 0);
      (c.read(appSecurityProvider.notifier) as _Security).lockForTest();
      expect(c.read(provider).value, isNull);
    },
  );

  test(
    'a completion during a cached read is coalesced into a fresh read',
    () async {
      api.cachedAddress = 'latest-a';
      api.cachedReadGate = Completer<String?>();
      final provider = bonsaiReceiveAddressProvider('a');
      final subscription = c.listen(provider, (_, _) {});
      addTearDown(subscription.close);
      await api.cachedReadStarted.future;
      c.read(quantumSafeDiscoveryRevisionProvider.notifier).updated();
      api.cachedReadGate!.complete('previous-a');
      await Future<void>.delayed(Duration.zero);
      expect(c.read(provider).value, 'latest-a');
      expect(api.cachedReads, 2);
      api.failCachedRead = true;
      c.read(quantumSafeDiscoveryRevisionProvider.notifier).updated();
      await Future<void>.delayed(Duration.zero);
      expect(c.read(provider).value, 'latest-a');
      api.failCachedRead = false;
      api.cachedAddress = null;
      c.read(quantumSafeDiscoveryRevisionProvider.notifier).updated();
      await Future<void>.delayed(Duration.zero);
      expect(c.read(provider).value, isNull);
    },
  );

  test('late reads cannot publish after an account round trip', () async {
    api.cachedAddress = 'current-a';
    api.cachedReadGate = Completer<String?>();
    final provider = bonsaiReceiveAddressProvider('a');
    final subscription = c.listen(provider, (_, _) {});
    addTearDown(subscription.close);
    await api.cachedReadStarted.future;
    final accounts = c.read(accountProvider.notifier) as _Accounts;
    accounts.activate('b');
    expect(c.read(provider).value, isNull);
    accounts.activate('a');
    await Future<void>.delayed(Duration.zero);
    expect(c.read(provider).value, 'current-a');
    api.cachedReadGate!.complete('obsolete-a');
    await Future<void>.delayed(Duration.zero);
    expect(c.read(provider).value, 'current-a');
  });

  test('a paid receiver is shown again only after consent', () async {
    api.cachedAddress = 'paid-a';
    api.paid = true;
    final provider = bonsaiReceiveAddressProvider('a');
    final subscription = c.listen(provider, (_, _) {});
    addTearDown(subscription.close);
    await Future<void>.delayed(Duration.zero);
    expect(c.read(provider).error, isA<BonsaiReuseConsentRequired>());
    expect(c.read(provider).hasValue, isFalse);
    // A discovery update does not show it either.
    c.read(quantumSafeDiscoveryRevisionProvider.notifier).updated();
    await Future<void>.delayed(Duration.zero);
    expect(c.read(provider).error, isA<BonsaiReuseConsentRequired>());

    c.read(provider.notifier).allowReuse();
    await Future<void>.delayed(Duration.zero);
    expect(c.read(provider).value, 'paid-a');
    c.read(quantumSafeDiscoveryRevisionProvider.notifier).updated();
    await Future<void>.delayed(Duration.zero);
    expect(c.read(provider).value, 'paid-a');
  });

  test('a receiver paid while shown is hidden until consent', () async {
    api.cachedAddress = 'shown-a';
    final provider = bonsaiReceiveAddressProvider('a');
    final subscription = c.listen(provider, (_, _) {});
    addTearDown(subscription.close);
    await Future<void>.delayed(Duration.zero);
    expect(c.read(provider).value, 'shown-a');
    api.paid = true;
    c.read(quantumSafeDiscoveryRevisionProvider.notifier).updated();
    await Future<void>.delayed(Duration.zero);
    expect(c.read(provider).error, isA<BonsaiReuseConsentRequired>());
  });

  test('Move in reuses the paid receiver without asking', () async {
    api.paid = true;
    expect(
      await c
          .read(receiveAddressServiceProvider)
          .prepareBonsaiReceiveAddress('a', allowReuse: true),
      'turegtest-disposable',
    );
    expect(api.reuseAllowedOnIssue, [true]);
    await expectLater(
      c.read(receiveAddressServiceProvider).prepareBonsaiReceiveAddress('a'),
      throwsA(isA<BonsaiReuseConsentRequired>()),
    );
  });

  test(
    'Move in preparation keeps discovery even with a cached receiver',
    () async {
      api.cachedAddress = 'cached-a';
      expect(
        await c
            .read(receiveAddressServiceProvider)
            .prepareBonsaiReceiveAddress('a'),
        'turegtest-disposable',
      );
      expect(api.calls, 1);
      expect(api.addressCalls, 1);
      expect(api.cachedReads, 0);
    },
  );

  test(
    'reset drains an accepted cache-only read before deleting the DB',
    () async {
      api.cachedReadGate = Completer<String?>();
      final read = c
          .read(receiveAddressServiceProvider)
          .readCachedBonsaiReceiveAddress('a');
      await api.cachedReadStarted.future;
      final lifecycle = c.read(quantumSafeOperationLifecycleProvider);
      var drained = false;
      final drain = lifecycle.quiesceAndDrain().then((_) => drained = true);
      await Future<void>.delayed(Duration.zero);
      expect(drained, isFalse);
      api.cachedReadGate!.complete('cached-a');
      expect(await read, 'cached-a');
      await drain;
      expect(drained, isTrue);
      lifecycle.resume();
    },
  );

  test('lock during seedless discovery prevents any secret use', () async {
    api.gate = Completer<bool>();
    final work = c.read(quantumSafeDiscoveryProvider).refresh('a');
    final assertion = expectLater(work, throwsStateError);
    await Future.any([
      api.started.future.timeout(const Duration(seconds: 3)),
      work.then(
        (_) => throw StateError('Discovery returned before native call'),
      ),
    ]);
    (c.read(appSecurityProvider.notifier) as _Security).lockForTest();
    api.gate!.complete(false);
    await assertion;
    expect(api.secretCalls, 0);
  });

  test(
    'account switch during discovery prevents credentials for the old account',
    () async {
      api.gate = Completer<bool>();
      final work = c.read(quantumSafeDiscoveryProvider).refresh('a');
      final assertion = expectLater(work, throwsStateError);
      await Future.any([
        api.started.future.timeout(const Duration(seconds: 3)),
        work.then(
          (_) => throw StateError('Discovery returned before native call'),
        ),
      ]);
      (c.read(accountProvider.notifier) as _Accounts).activate('b');
      api.gate!.complete(false);
      await assertion;
      expect(api.secretCalls, 0);
    },
  );

  test(
    'endpoint change rejects the stale discovery without requesting secrets',
    () async {
      api.gate = Completer<bool>();
      final work = c.read(quantumSafeDiscoveryProvider).refresh('a');
      final assertion = expectLater(work, throwsStateError);
      await Future.any([
        api.started.future.timeout(const Duration(seconds: 3)),
        work.then(
          (_) => throw StateError('Discovery returned before native call'),
        ),
      ]);
      (c.read(rpcEndpointFailoverProvider.notifier) as _Failover)
          .changeEndpoint();
      api.gate!.complete(false);
      await assertion;
      expect(api.secretCalls, 0);
    },
  );

  test('reset drain covers Receive through the address issuance', () async {
    api.addressGate = Completer<String?>();
    final receive = c
        .read(receiveAddressServiceProvider)
        .loadBonsaiReceiveAddress('a');
    await api.addressStarted.future;
    var drained = false;
    final lifecycle = c.read(quantumSafeOperationLifecycleProvider);
    final drain = lifecycle.quiesceAndDrain().then((_) => drained = true);
    await Future<void>.delayed(Duration.zero);
    expect(drained, isFalse);
    await expectLater(
      c.read(quantumSafeDiscoveryProvider).refresh('a'),
      throwsStateError,
    );
    api.addressGate!.complete('turegtest-disposable');
    await receive;
    await drain;
    expect(drained, isTrue);
    lifecycle.resume();
  });

  test('hardware account is refused before network discovery', () async {
    (c.read(accountProvider.notifier) as _Accounts).hardware();
    await expectLater(
      c.read(quantumSafeDiscoveryProvider).refresh('a'),
      throwsStateError,
    );
    expect(api.calls, 0);
  });
}

class _Accounts extends AccountNotifier {
  @override
  AccountState build() => const AccountState(
    accounts: [
      AccountInfo(uuid: 'a', name: 'A', order: 0),
      AccountInfo(uuid: 'b', name: 'B', order: 1),
    ],
    activeAccountUuid: 'a',
  );
  void activate(String id) =>
      state = AsyncData(state.requireValue.copyWith(activeAccountUuid: id));
  void hardware() => state = const AsyncData(
    AccountState(
      accounts: [
        AccountInfo(uuid: 'a', name: 'Hardware', order: 0, isHardware: true),
      ],
      activeAccountUuid: 'a',
    ),
  );
  @override
  Future<Uint8List?> getMnemonicBytesForAccount(String uuid) async =>
      Uint8List.fromList([1, 2, 3]);
}

class _Security extends AppSecurityNotifier {
  @override
  AppSecurityState build() =>
      const AppSecurityState(isPasswordConfigured: true, isUnlocked: true);
  void lockForTest() => state = state.copyWith(isUnlocked: false);
  @override
  String requireSessionPasswordForNativeSecretUse() =>
      'disposable-test-password';
}

class _Endpoint extends RpcEndpointNotifier {
  @override
  RpcEndpointConfig build() => defaultRpcEndpointConfig('regtest');
}

class _Failover extends RpcEndpointFailoverNotifier {
  @override
  RpcEndpointFailoverState build() {
    final endpoint = ref.read(rpcEndpointProvider);
    return RpcEndpointFailoverState(
      primary: endpoint,
      current: endpoint,
      fallbackCandidates: const [],
    );
  }

  @override
  Future<RpcEndpointConfig> ensureReady() async => state.current;
  void changeEndpoint() => state = state.copyWith(
    current: state.current.copyWith(lightwalletdUrl: 'http://127.0.0.1:19068'),
  );
}

class _Api implements RustLibApi {
  int calls = 0, secretCalls = 0, addressCalls = 0;
  String? cachedAddress;
  int cachedReads = 0;
  bool failCachedRead = false;
  bool paid = false;
  List<bool> reuseAllowedOnIssue = [];
  Completer<String?>? cachedReadGate;
  Completer<void> cachedReadStarted = Completer<void>();
  Completer<bool>? gate;
  Completer<String?>? addressGate;
  Completer<void> started = Completer<void>(),
      addressStarted = Completer<void>();
  void reset() {
    cachedAddress = null;
    cachedReads = 0;
    failCachedRead = false;
    paid = false;
    reuseAllowedOnIssue = [];
    cachedReadGate = null;
    cachedReadStarted = Completer<void>();
    calls = 0;
    secretCalls = 0;
    addressCalls = 0;
    gate = null;
    addressGate = null;
    started = Completer<void>();
    addressStarted = Completer<void>();
  }

  @override
  Future<bool> crateApiSyncRefreshBonsaiAccount({
    required String dbPath,
    required String network,
    required String lightwalletdUrl,
    required String accountUuid,
    Uint8List? mnemonicBytes,
    String? password,
  }) async {
    calls++;
    if (!started.isCompleted) started.complete();
    if (mnemonicBytes != null || password != null) {
      secretCalls++;
      return true;
    }
    return calls == 1 && gate != null ? gate!.future : true;
  }

  @override
  Future<BonsaiReceiveAddress?> crateApiWalletGetCachedBonsaiReceiveAddress({
    required String dbPath,
    required String network,
    required String accountUuid,
    required bool allowReuse,
  }) async {
    cachedReads++;
    if (!cachedReadStarted.isCompleted) cachedReadStarted.complete();
    if (failCachedRead) throw StateError('cached read failed');
    final address = cachedReads == 1 && cachedReadGate != null
        ? await cachedReadGate!.future
        : cachedAddress;
    return address == null ? null : _result(address, allowReuse);
  }

  @override
  Future<BonsaiReceiveAddress> crateApiWalletGetBonsaiReceiveAddress({
    required String dbPath,
    required String network,
    required String accountUuid,
    Uint8List? mnemonicBytes,
    required bool allowReuse,
  }) async {
    addressCalls++;
    reuseAllowedOnIssue.add(allowReuse);
    if (!addressStarted.isCompleted) addressStarted.complete();
    final address =
        await (addressGate?.future ??
            Future<String?>.value('turegtest-disposable'));
    return address == null
        ? const BonsaiReceiveAddress(reused: false, reuseConsentRequired: false)
        : _result(address, allowReuse);
  }

  /// The fake's receiver has been paid when [paid] is set.
  BonsaiReceiveAddress _result(String address, bool allowReuse) =>
      paid && !allowReuse
      ? const BonsaiReceiveAddress(reused: false, reuseConsentRequired: true)
      : BonsaiReceiveAddress(
          address: address,
          reused: paid,
          reuseConsentRequired: false,
        );

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Paths extends Fake
    with MockPlatformInterfaceMixin
    implements PathProviderPlatform {
  _Paths(this.path);
  final String path;
  @override
  Future<String?> getApplicationSupportPath() async => path;
}
