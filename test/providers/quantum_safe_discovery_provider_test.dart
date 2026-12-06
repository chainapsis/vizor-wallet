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
import 'package:zcash_wallet/src/providers/rpc_endpoint_failover_provider.dart';
import 'package:zcash_wallet/src/providers/rpc_endpoint_provider.dart';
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

  test('Ledger account is refused before network discovery', () async {
    (c.read(accountProvider.notifier) as _Accounts).hardware(
      HardwareSignerKind.ledger,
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
  Completer<bool>? gate;
  Completer<String?>? addressGate;
  Completer<void> started = Completer<void>(),
      addressStarted = Completer<void>();
  void reset() {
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
  Future<String?> crateApiWalletGetBonsaiReceiveAddress({
    required String dbPath,
    required String network,
    required String accountUuid,
    Uint8List? mnemonicBytes,
  }) async {
    addressCalls++;
    if (!addressStarted.isCompleted) addressStarted.complete();
    return addressGate?.future ?? 'turegtest-disposable';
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
