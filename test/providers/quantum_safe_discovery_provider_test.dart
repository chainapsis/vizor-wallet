import 'package:zcash_wallet/src/app_bootstrap.dart';
import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart' show ThemeMode;

// ignore: depend_on_referenced_packages
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
// ignore: depend_on_referenced_packages
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zcash_wallet/src/core/config/rpc_endpoint_config.dart';
import 'package:zcash_wallet/src/providers/post_quantum_activation_provider.dart';
import 'package:zcash_wallet/src/features/quantum_safe/quantum_safe_hardware.dart';
import 'package:zcash_wallet/src/core/storage/app_secure_store.dart';

import 'package:zcash_wallet/src/providers/account_provider.dart';
import 'package:zcash_wallet/src/providers/app_security_provider.dart';
import 'package:zcash_wallet/src/providers/quantum_safe_discovery_provider.dart';
import 'package:zcash_wallet/src/providers/receive_address_provider.dart';
import 'package:zcash_wallet/src/providers/sync_provider.dart';
import '../fakes/fake_sync_notifier.dart';
import 'package:zcash_wallet/src/providers/rpc_endpoint_failover_provider.dart';
import 'package:zcash_wallet/src/providers/rpc_endpoint_provider.dart';
import 'package:zcash_wallet/src/rust/frb_generated.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final api = _Api();
  late Directory support;
  late ProviderContainer c;
  final originalPaths = PathProviderPlatform.instance;
  ProviderContainer containerFor(
    String network, {
    bool bonsai = true,
    bool bonsaiHardware = true,
  }) => ProviderContainer(
    overrides: [
      appBootstrapProvider.overrideWithValue(
        AppBootstrapState(
          initialLocation: '/home',
          initialAccountState: const AccountState(),
          initialSyncSnapshot: AppSyncSnapshot.empty,
          network: network,
          rpcEndpointConfig: defaultRpcEndpointConfig(network),
          themeMode: ThemeMode.system,
          privacyModeEnabled: false,
          isPasswordConfigured: true,
          isUnlocked: true,
          passwordRotationRecoveryFailed: false,
        ),
      ),
      postQuantumActiveProvider.overrideWithValue(bonsai),
      bonsaiHardwareEnabledProvider.overrideWithValue(bonsaiHardware),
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
  setUpAll(() => RustLib.initMock(api: api));
  tearDownAll(RustLib.dispose);
  setUp(() async {
    api.reset();
    FlutterSecureStorage.setMockInitialValues({
      kWalletDbNameKey: 'discovery.db',
    });
    support = Directory.systemTemp.createTempSync('vizor-pq-discovery-');
    PathProviderPlatform.instance = _Paths(support.path);
    c = containerFor('regtest');
    await c.read(accountProvider.future);
  });
  tearDown(() async {
    c.dispose();
    AppSecureStore.instance.clearSessionPassword();
    await support.delete(recursive: true);
    PathProviderPlatform.instance = originalPaths;
  });

  test('Ledger stays excluded even when Keystone is enabled', () async {
    (c.read(accountProvider.notifier) as _Accounts).hardware(
      HardwareSignerKind.ledger,
    );
    await expectLater(
      c.read(quantumSafeDiscoveryProvider).refresh('a'),
      throwsStateError,
    );
    expect(api.calls, 0);
  });
  test('Keystone is refused before network discovery without hardware vault '
      'signing', () async {
    c.dispose();
    c = containerFor('regtest', bonsaiHardware: false);
    await c.read(accountProvider.future);
    (c.read(accountProvider.notifier) as _Accounts).hardware(
      HardwareSignerKind.keystone,
    );
    await expectLater(
      c.read(quantumSafeDiscoveryProvider).refresh('a'),
      throwsStateError,
    );
    expect(api.calls, 0);
  });

  test(
    'Keystone discovery that needs keys asks the device, not a seed',
    () async {
      (c.read(accountProvider.notifier) as _Accounts).hardware(
        HardwareSignerKind.keystone,
      );
      api.gate = Completer<bool>()..complete(false);
      await expectLater(
        c.read(quantumSafeDiscoveryProvider).refresh('a'),
        throwsA(isA<KeystoneBonsaiKeysNeeded>()),
      );
      expect(api.calls, 1);
      expect(api.secretCalls, 0);
    },
  );

  test('Keystone Receive keeps its key request across cached reads', () async {
    (c.read(accountProvider.notifier) as _Accounts).hardware(
      HardwareSignerKind.keystone,
    );
    api.keysMissing = true;
    final provider = bonsaiReceiveAddressProvider('a');
    final subscription = c.listen(provider, (_, _) {});
    addTearDown(subscription.close);
    await api.started.future;
    await Future<void>.delayed(Duration.zero);
    expect(c.read(provider).error, isA<KeystoneBonsaiKeysNeeded>());
    c.read(quantumSafeDiscoveryRevisionProvider.notifier).updated();
    await Future<void>.delayed(Duration.zero);
    expect(c.read(provider).error, isA<KeystoneBonsaiKeysNeeded>());
    expect(api.secretCalls, 0);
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
  void hardware(HardwareSignerKind kind) => state = AsyncData(
    AccountState(
      accounts: [
        AccountInfo(
          uuid: 'a',
          name: 'Hardware',
          order: 0,
          isHardware: true,
          hardwareSignerKind: kind,
        ),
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
  RpcEndpointConfig build() => ref.read(appBootstrapProvider).rpcEndpointConfig;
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
  final networks = <String>[];
  String? cachedAddress;
  int cachedReads = 0;
  bool failCachedRead = false;
  bool keysMissing = false;
  Completer<String?>? cachedReadGate;
  Completer<void> cachedReadStarted = Completer<void>();
  Completer<bool>? gate;
  Completer<String?>? addressGate;
  Completer<void> started = Completer<void>(),
      addressStarted = Completer<void>();
  void reset() {
    networks.clear();
    cachedAddress = null;
    cachedReads = 0;
    failCachedRead = false;
    keysMissing = false;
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
    networks.add(network);
    calls++;
    if (!started.isCompleted) started.complete();
    if (mnemonicBytes != null || password != null) {
      secretCalls++;
      return true;
    }
    return calls == 1 && gate != null ? gate!.future : !keysMissing;
  }

  @override
  Future<String?> crateApiWalletGetCachedBonsaiReceiveAddress({
    required String dbPath,
    required String network,
    required String accountUuid,
  }) async {
    networks.add(network);
    cachedReads++;
    if (!cachedReadStarted.isCompleted) cachedReadStarted.complete();
    if (failCachedRead) throw StateError('cached read failed');
    return cachedReads == 1 && cachedReadGate != null
        ? cachedReadGate!.future
        : cachedAddress;
  }

  @override
  Future<String?> crateApiWalletGetBonsaiReceiveAddress({
    required String dbPath,
    required String network,
    required String accountUuid,
    Uint8List? mnemonicBytes,
  }) async {
    networks.add(network);
    addressCalls++;
    if (!addressStarted.isCompleted) addressStarted.complete();
    final address = addressGate == null
        ? (network == 'test' ? 'tutest-disposable' : 'turegtest-disposable')
        : await addressGate!.future;
    cachedAddress = address;
    return address;
  }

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
