import 'package:zcash_wallet/src/providers/post_quantum_activation_provider.dart';
import 'package:zcash_wallet/src/app_bootstrap.dart';
import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'package:flutter/foundation.dart'
    show TargetPlatform, debugDefaultTargetPlatformOverride;
import 'package:flutter/material.dart' show ThemeMode;

// ignore: depend_on_referenced_packages
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
// ignore: depend_on_referenced_packages
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zcash_wallet/src/core/config/rpc_endpoint_config.dart';
import 'package:zcash_wallet/src/core/config/bonsai_regtest.dart';
import 'package:zcash_wallet/src/features/quantum_safe/private_retrieval.dart';
import 'package:zcash_wallet/src/features/quantum_safe/quantum_safe_hardware.dart';
import 'package:zcash_wallet/src/core/storage/app_secure_store.dart';
import 'package:zcash_wallet/src/features/send/services/quantum_safe_operation_lifecycle.dart';
import 'package:zcash_wallet/src/providers/account_provider.dart';
import 'package:zcash_wallet/src/features/keystone/widgets/keystone_bonsai_keys_dialog.dart';
import 'package:zcash_wallet/src/providers/enhance_pir_provider.dart';
import 'package:zcash_wallet/src/providers/app_security_provider.dart';
import 'package:zcash_wallet/src/providers/quantum_safe_discovery_provider.dart';
import 'package:zcash_wallet/src/providers/receive_address_provider.dart';
import 'package:zcash_wallet/src/providers/sync_provider.dart';
import '../fakes/fake_sync_notifier.dart';
import 'package:zcash_wallet/src/providers/rpc_endpoint_failover_provider.dart';
import 'package:zcash_wallet/src/providers/rpc_endpoint_provider.dart';
import 'package:zcash_wallet/src/rust/frb_generated.dart';
import 'package:zcash_wallet/src/features/ledger/ledger_capability.dart';
import 'package:zcash_wallet/src/features/ledger/services/ledger_device_selection.dart';
import 'package:zcash_wallet/src/features/ledger/services/ledger_app_readiness_service.dart';
import 'package:zcash_wallet/src/rust/api/ledger.dart' show LedgerDeviceApp;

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
    bool privateQueries = false,
    FakeSyncNotifier? sync,
  }) => ProviderContainer(
    overrides: [
      enhancePirProvider.overrideWithBuild((_, _) => privateQueries),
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
      bonsaiConfiguredProvider.overrideWithValue(bonsai),
      postQuantumActiveProvider.overrideWithValue(bonsai),
      bonsaiHardwareEnabledProvider.overrideWithValue(bonsaiHardware),
      syncProvider.overrideWith(
        () => sync ?? FakeSyncNotifier(SyncState(accountUuid: 'a')),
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

  for (final network in ['regtest', 'test']) {
    test(
      '$network receive provider displays a cached address during sync',
      () async {
        c.dispose();
        c = containerFor(network);
        await c.read(accountProvider.future);
        (c.read(syncProvider.notifier) as FakeSyncNotifier).emit(
          SyncState(accountUuid: 'a', isSyncing: true),
        );
        api.cachedAddress = 'cached-$network';
        final provider = bonsaiReceiveAddressProvider('a');
        final subscription = c.listen(provider, (_, _) {});
        addTearDown(subscription.close);
        await Future<void>.delayed(Duration.zero);
        expect(c.read(provider).value, 'cached-$network');
        expect(api.networks, [network]);
        expect(api.calls, 0);
        expect(api.addressCalls, 0);
      },
    );

    test(
      '$network receive provider prepares its first address after sync',
      () async {
        c.dispose();
        c = containerFor(network);
        await c.read(accountProvider.future);
        (c.read(syncProvider.notifier) as FakeSyncNotifier).emit(
          SyncState(accountUuid: 'a', isSyncComplete: true),
        );
        final provider = bonsaiReceiveAddressProvider('a');
        final subscription = c.listen(provider, (_, _) {});
        addTearDown(subscription.close);
        await Future<void>.delayed(Duration.zero);
        expect(
          c.read(provider).value,
          network == 'test' ? 'tutest-disposable' : 'turegtest-disposable',
        );
        expect(api.calls, 1);
        expect(api.addressCalls, 1);
        expect(api.networks, everyElement(network));
      },
    );
  }

  for (final network in ['main', 'test', 'regtest']) {
    test(
      '$network receive provider does not read without Bonsai support',
      () async {
        c.dispose();
        c = containerFor(network, bonsai: false);
        await c.read(accountProvider.future);
        api.cachedAddress = 'must-not-display';
        final provider = bonsaiReceiveAddressProvider('a');
        final subscription = c.listen(provider, (_, _) {});
        addTearDown(subscription.close);
        await Future<void>.delayed(Duration.zero);
        expect(c.read(provider).value, isNull);
        expect(api.cachedReads, 0);
        expect(api.addressCalls, 0);
      },
    );
  }

  for (final private in [false, true]) {
    test('discovery waits out a change of Private queries, then runs '
        '(private=$private)', () async {
      c.dispose();
      c = containerFor('regtest', privateQueries: private);
      await c.read(accountProvider.future);
      final transition = c.read(enhancePirTransitionProvider.notifier);
      final service = c.read(quantumSafeDiscoveryProvider);
      transition.update(EnhancePirTransition.changing);
      await expectLater(service.refresh('a'), throwsStateError);
      expect(api.calls, 0);

      // One that was already running refills no keys meanwhile.
      transition.update(null);
      api.gate = Completer<bool>();
      final running = service.refresh('a');
      await api.started.future;
      transition.update(EnhancePirTransition.changing);
      final refused = expectLater(running, throwsStateError);
      api.gate!.complete(false);
      await refused;
      expect((api.calls, api.secretCalls), (1, 0));

      transition.update(null);
      expect(c.read(enhancePirProvider), private);
      await service.refresh('a');
      expect(api.calls, 2);
    });
  }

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

  test('reset stops a running discovery instead of waiting it out', () async {
    api.gate = Completer<bool>();
    final work = c.read(quantumSafeDiscoveryProvider).refresh('a');
    final stopped = expectLater(work, throwsA(anything));
    await api.started.future;
    final lifecycle = c.read(quantumSafeOperationLifecycleProvider);
    final drain = lifecycle.quiesceAndDrain();
    expect(api.pauses, [true]);
    api.gate!.completeError('stopped');
    await drain;
    await stopped;
    // It stays paused until the wallet change is over.
    expect(api.pauses, [true]);
    lifecycle.resume();
    expect(api.pauses, [true, false]);
  });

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

  test('macOS cancelling the Ledger picker returns Receive to setup', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    c.dispose();
    c = containerFor('test');
    await c.read(accountProvider.future);
    (c.read(accountProvider.notifier) as _Accounts).hardware(
      HardwareSignerKind.ledger,
    );
    api.keysMissing = true;
    final provider = bonsaiReceiveAddressProvider('a');
    final sub = c.listen(provider, (_, _) {});
    addTearDown(sub.close);
    await c.read(syncProvider.future);
    await Future<void>.delayed(Duration.zero);
    expect(c.read(provider).error, isA<HardwareAddressPreparationRequired>());
    expect(c.read(ledgerDeviceSelectionProvider), isNull);
    final result = c.read(provider.notifier).retryAddress();
    for (
      var i = 0;
      i < 25 && c.read(ledgerDeviceSelectionProvider) == null;
      i++
    ) {
      await Future<void>.delayed(Duration.zero);
    }
    final pending = c.read(ledgerDeviceSelectionProvider);
    expect(pending?.useBonsaiPicker, isTrue);
    pending!.cancel();
    await result;
    expect(c.read(provider).error, isA<HardwareAddressPreparationRequired>());
    expect(api.deviceReads, 0);
    expect(api.refills, 0);
  });

  group('Ledger discovery on a USB-only desktop', () {
    setUp(() async {
      debugDefaultTargetPlatformOverride = TargetPlatform.linux;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      c.dispose();
      c = containerFor('test');
      await c.read(accountProvider.future);
      (c.read(accountProvider.notifier) as _Accounts).hardware(
        HardwareSignerKind.ledger,
      );
    });

    test(
      'stored public keys suffice without a connected Ledger or cached version',
      () async {
        await c.read(syncProvider.future);
        final result = await c
            .read(syncProvider.notifier)
            .runWithAuthoritativeSpendable(
              accountUuid: 'a',
              quantumSafe: true,
              operation: () async => 'ready',
            );
        expect(result, 'ready');
        expect(api.networks, ['test']);
        expect(api.deviceReads, 0);
        expect(api.refills, 0);
        expect(api.secretCalls, 0);
      },
    );

    test('Retry after a failed address read never asks for a device', () async {
      api.failCachedRead = true;
      api.keysMissing = true;
      final provider = bonsaiReceiveAddressProvider('a');
      final sub = c.listen(provider, (_, _) {});
      addTearDown(sub.close);
      await c.read(syncProvider.future);
      await Future<void>.delayed(Duration.zero);
      expect(c.read(provider).hasError, isTrue);

      api.failCachedRead = false;
      api.cachedAddress = 'cached-a';
      await c.read(provider.notifier).retryAddress();
      await c.pump();
      await Future<void>.delayed(Duration.zero);
      expect(c.read(provider).value, 'cached-a');
      expect(api.deviceReads, 0);
      expect(api.refills, 0);
    });

    test('a stored key waits for discovery without another approval', () async {
      api.storedKey = true;
      final provider = bonsaiReceiveAddressProvider('a');
      final sub = c.listen(provider, (_, _) {});
      addTearDown(sub.close);
      await c.read(syncProvider.future);
      await Future<void>.delayed(Duration.zero);
      expect(c.read(provider).error, isA<HardwareAddressSyncPending>());
      api.cachedAddress = 'issued-a';
      c.read(quantumSafeDiscoveryRevisionProvider.notifier).updated();
      await Future<void>.delayed(Duration.zero);
      expect(c.read(provider).value, 'issued-a');
      expect(api.deviceReads, 0);
      expect(api.refills, 0);
    });

    test('a finished discovery publishes the address it found', () async {
      api.storedKey = true;
      final provider = bonsaiReceiveAddressProvider('a');
      final sub = c.listen(provider, (_, _) {});
      addTearDown(sub.close);
      await c.read(syncProvider.future);
      await Future<void>.delayed(Duration.zero);
      expect(c.read(provider).error, isA<HardwareAddressSyncPending>());
      api.cachedAddress = 'found-a';
      await c.read(quantumSafeDiscoveryProvider).refresh('a');
      await Future<void>.delayed(Duration.zero);
      expect(c.read(provider).value, 'found-a');
      expect(api.deviceReads, 0);
    });

    test('pending private discovery reads as syncing, not a failure', () async {
      final provider = bonsaiReceiveAddressProvider('a');
      final sub = c.listen(provider, (_, _) {});
      addTearDown(sub.close);
      await c.read(syncProvider.future);
      await Future<void>.delayed(Duration.zero);
      api.failures.add('private post-quantum discovery is still catching up');
      await c.read(provider.notifier).retryAddress();
      expect(c.read(provider).error, isA<HardwareAddressSyncPending>());
      expect(api.deviceReads, 0);
    });

    test(
      'Receive and sync cannot prompt before or after a failed request',
      () async {
        api.keysMissing = true;
        final provider = bonsaiReceiveAddressProvider('a');
        final sub = c.listen(provider, (_, _) {});
        addTearDown(sub.close);
        await c.read(syncProvider.future);
        await Future<void>.delayed(Duration.zero);
        expect(
          c.read(provider).error,
          isA<HardwareAddressPreparationRequired>(),
        );
        await c.read(quantumSafeDiscoveryProvider).refresh('a');
        expect(api.deviceReads, 0);
        expect(api.refills, 0);

        await c.read(provider.notifier).retryAddress();
        expect(c.read(provider).hasError, isTrue);
        expect(api.deviceReads, 1);
        api.connected = true;
        final sync = c.read(syncProvider.notifier) as FakeSyncNotifier;
        sync.emit(SyncState(accountUuid: 'a', isSyncing: true));
        sync.emit(SyncState(accountUuid: 'a', isSyncComplete: true));
        c.read(quantumSafeDiscoveryRevisionProvider.notifier).updated();
        await Future<void>.delayed(Duration.zero);
        expect(api.deviceReads, 1);
        expect(api.refills, 0);

        await c.read(provider.notifier).retryAddress();
        expect(c.read(provider).value, 'tutest-disposable');
        expect(api.refills, 1);
        expect(api.secretCalls, 0);
      },
    );

    test(
      'the dashboard version never triggers a Zcash update prompt',
      () async {
        api.keysMissing = api.connected = true;
        api.deviceName = 'BOLOS';
        api.deviceVersion = '1.0.0';
        await c.read(syncProvider.future);
        await expectLater(
          c
              .read(quantumSafeDiscoveryProvider)
              .refresh('a', policy: HardwareKeyPolicy.userInitiated),
          throwsA(
            isA<LedgerAppReadinessException>().having(
              (e) => e.reason,
              'reason',
              LedgerAppReadinessReason.openZcashApp,
            ),
          ),
        );
        expect(api.refills, 0);
      },
    );

    test('Receive checks the connected app again after an update', () async {
      api.keysMissing = api.connected = true;
      api.deviceVersion = '3.12.0';
      final provider = bonsaiReceiveAddressProvider('a');
      final sub = c.listen(provider, (_, _) {});
      addTearDown(sub.close);
      await c.read(syncProvider.future);
      await Future<void>.delayed(Duration.zero);
      await c.read(provider.notifier).retryAddress();
      expect(c.read(provider).error, isA<LedgerBonsaiUpdateRequired>());
      expect(api.refills, 0);
      api.deviceVersion = '3.12.1';
      await c.read(provider.notifier).retryAddress();
      expect(c.read(provider).value, 'tutest-disposable');
      expect(api.deviceReads, 2);
      expect(api.refills, 1);
    });

    test('only an explicit send can request missing hardware keys', () async {
      await c.read(syncProvider.future);
      api.keysMissing = api.connected = true;
      for (final explicit in [false, true]) {
        await c
            .read(syncProvider.notifier)
            .runWithAuthoritativeSpendable(
              accountUuid: 'a',
              quantumSafe: true,
              prepareHardwareKeys: explicit,
              operation: () async {},
            );
        expect(api.refills, explicit ? 1 : 0);
      }
      expect(api.secretCalls, 0);
    });

    test('a failed index lookup does not start key provisioning', () async {
      api.gate = Completer<bool>();
      final check = expectLater(
        c.read(quantumSafeDiscoveryProvider).refresh('a'),
        throwsException,
      );
      await api.started.future;
      api.gate!.completeError(Exception('network unavailable'));
      await check;
      expect(api.deviceReads, 0);
      expect(api.secretCalls, 0);
    });
  });

  for (final platform in [TargetPlatform.android, TargetPlatform.iOS]) {
    test('Ledger background discovery on $platform never opens BLE', () async {
      debugDefaultTargetPlatformOverride = platform;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      (c.read(accountProvider.notifier) as _Accounts).hardware(
        HardwareSignerKind.ledger,
      );
      api.keysMissing = true;
      await c.read(quantumSafeDiscoveryProvider).refresh('a');
      expect(api.calls, 1);
      expect(api.deviceReads, 0);
      expect(api.refills, 0);
      expect(api.secretCalls, 0);
    });
  }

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

  for (final private in [false, true]) {
    test(
      'Keystone key sharing waits for a scan as Receive does (private=$private)',
      () async {
        c.dispose();
        final sync = _CatchUp();
        c = containerFor('test', privateQueries: private, sync: sync);
        await c.read(accountProvider.future);
        (c.read(accountProvider.notifier) as _Accounts).hardware(
          HardwareSignerKind.keystone,
        );
        api.failures.add('wallet scan changed during discovery');
        expect(await c.read(keystoneBonsaiKeyRequestProvider)(c, 'a'), isNull);
        expect(api.keyRequests, 2);
        expect(sync.followupsAllowed, [private]);
      },
    );
  }

  for (final (kind, missing) in [
    (HardwareSignerKind.keystone, isA<KeystoneBonsaiKeysNeeded>()),
    (HardwareSignerKind.vault, isA<VaultQuantumSafeKeyRequired>()),
  ]) {
    for (final stored in [false, true]) {
      test(
        '$kind Receive waits for a scan only with stored keys (stored=$stored)',
        () async {
          c.dispose();
          final sync = _PendingScan();
          c = containerFor('test', sync: sync);
          await c.read(accountProvider.future);
          (c.read(accountProvider.notifier) as _Accounts).hardware(kind);
          api.storedKey = stored;
          api.gate = Completer<bool>();
          final provider = bonsaiReceiveAddressProvider('a');
          final subscription = c.listen(provider, (_, _) {});
          addTearDown(subscription.close);
          await Future<void>.delayed(Duration.zero);
          expect(sync.waits, stored ? 1 : 0);
          expect(api.calls, 0);
          expect(api.addressCalls, 0);
          if (!stored) {
            expect(c.read(provider).error, missing);
            // Even if the key has just landed, only invalidation may restart preparation.
            api.storedKey = true;
            sync.reportFollowupUpdated();
            await Future<void>.delayed(Duration.zero);
            expect(sync.waits, 0);
            expect(api.calls, 0);
            expect(c.read(provider).error, missing);
            c.invalidate(provider);
            await c.pump();
            await Future<void>.delayed(Duration.zero);
            expect(sync.waits, 1);
          }
          expect(c.read(provider).isLoading, isTrue);
          sync.scan.complete();
          await Future<void>.delayed(Duration.zero);
          expect(api.calls, 1);
          expect(api.addressCalls, 0);
          final refusal = StateError('private retrieval is required');
          api.gate!.completeError(refusal);
          await Future<void>.delayed(Duration.zero);
          expect(c.read(provider).error, same(refusal));
          expect(api.addressCalls, 0);
        },
      );
    }

    test(
      '$kind drops a cached address when the local key disappears',
      () async {
        c.dispose();
        c = containerFor('test');
        await c.read(accountProvider.future);
        (c.read(accountProvider.notifier) as _Accounts).hardware(kind);
        api.cachedAddress = 'cached-a';
        final provider = bonsaiReceiveAddressProvider('a');
        final subscription = c.listen(provider, (_, _) {});
        addTearDown(subscription.close);
        await Future<void>.delayed(Duration.zero);
        expect(c.read(provider).requireValue, 'cached-a');
        api.cachedAddress = null;
        c.read(quantumSafeDiscoveryRevisionProvider.notifier).updated();
        await Future<void>.delayed(Duration.zero);
        expect(c.read(provider).error, missing);
        expect(c.read(provider).hasValue, isFalse);
        expect(api.calls, 0);
      },
    );
  }

  group('private discovery', () {
    const pending = 'private post-quantum discovery is still catching up';
    const rounds = BonsaiReceiveAddressNotifier.maxPendingRetries;
    const delay = BonsaiReceiveAddressNotifier.privateRetryDelay;
    final provider = bonsaiReceiveAddressProvider('a');

    void receive(void Function(FakeAsync async) body) => fakeAsync((async) {
      final container = containerFor('regtest');
      container.read(accountProvider.future);
      async.flushMicrotasks();
      final subscription = container.listen(provider, (_, _) {});
      c.dispose();
      c = container;
      async.flushMicrotasks();
      body(async);
      subscription.close();
    });

    test('Receive keeps loading while the server catches up', () {
      api.failures.addAll([pending, pending]);
      receive((async) {
        expect(api.calls, 1);
        expect(c.read(provider).isLoading, isTrue);
        expect(c.read(provider).hasError, isFalse);
        async.elapse(delay);
        expect(api.calls, 2);
        expect(c.read(provider).isLoading, isTrue);
        async.elapse(delay);
        expect(api.calls, 3);
        expect(c.read(provider).value, 'turegtest-disposable');
      });
    });

    test('Receive offers other servers when one never catches up', () {
      api.failures.addAll(List.filled(rounds + 1, pending));
      receive((async) {
        async.elapse(delay * rounds);
        expect(api.calls, rounds + 1);
        expect(
          privateDiscoveryFailure(c.read(provider).error),
          PrivateDiscoveryFailure.pending,
        );
        async.elapse(delay * 3);
        expect(api.calls, rounds + 1);
        // A retry starts over, for example with the server just chosen.
        c.read(provider.notifier).retryAddress();
        async.elapse(delay);
        expect(c.read(provider).value, 'turegtest-disposable');
      });
    });

    test('Receive asks a failing server three times', () {
      const down = 'private post-quantum discovery failed: server unavailable';
      api.failures.addAll([down, down, down]);
      receive((async) {
        async.elapse(delay);
        expect(api.calls, 2);
        expect(c.read(provider).isLoading, isTrue);
        async.elapse(delay);
        expect(
          privateDiscoveryFailure(c.read(provider).error),
          PrivateDiscoveryFailure.server,
        );
        async.elapse(delay * 3);
        expect(api.calls, 3);
      });
    });

    group('with a Ledger key already stored', () {
      const down = 'private post-quantum discovery failed: server unavailable';
      late FakeSyncNotifier sync;

      void ledger(
        void Function(FakeAsync async) body, {
        bool privateQueries = true,
      }) => fakeAsync((async) {
        debugDefaultTargetPlatformOverride = TargetPlatform.linux;
        api.storedKey = true;
        sync = FakeSyncNotifier(SyncState(accountUuid: 'a'));
        final container = containerFor(
          'test',
          privateQueries: privateQueries,
          sync: sync,
        );
        container.read(accountProvider.future);
        async.flushMicrotasks();
        (container.read(accountProvider.notifier) as _Accounts).hardware(
          HardwareSignerKind.ledger,
        );
        final subscription = container.listen(provider, (_, _) {});
        c.dispose();
        c = container;
        async.elapse(Duration.zero);
        try {
          body(async);
          // Asking the server again never needs the device.
          expect(api.deviceReads, 0);
          expect(api.refills, 0);
        } finally {
          subscription.close();
          debugDefaultTargetPlatformOverride = null;
        }
      });

      void expectSyncing() =>
          expect(c.read(provider).error, isA<HardwareAddressSyncPending>());

      void completeSync(FakeAsync async) {
        sync.reportFollowupUpdated();
        async.elapse(Duration.zero);
      }

      for (final (error, tries, reason) in [
        (down, 3, PrivateDiscoveryFailure.server),
        (pending, rounds + 1, PrivateDiscoveryFailure.pending),
      ]) {
        test('Receive reports a server that never answers ($reason)', () {
          api.failures.addAll(List.filled(tries, error));
          ledger((async) {
            expectSyncing();
            async.elapse(delay * (tries - 2));
            expectSyncing();
            async.elapse(delay);
            expect(api.calls, tries);
            expect(privateDiscoveryFailure(c.read(provider).error), reason);

            // Later syncs neither hide the failure nor ask again.
            completeSync(async);
            async.elapse(delay * 3);
            expect(api.calls, tries);
            expect(privateDiscoveryFailure(c.read(provider).error), reason);

            c.read(provider.notifier).retryAddress();
            async.elapse(Duration.zero);
            expect(c.read(provider).value, 'tutest-disposable');
          });
        });
      }

      test('an address found in the background replaces the failure', () {
        api.failures.addAll([down, down, down]);
        ledger((async) {
          async.elapse(delay * 2);
          expect(
            c.read(provider).error,
            isNot(isA<HardwareAddressSyncPending>()),
          );
          api.cachedAddress = 'found-a';
          c.read(quantumSafeDiscoveryRevisionProvider.notifier).updated();
          async.elapse(Duration.zero);
          expect(c.read(provider).value, 'found-a');
        });
      });

      test('Receive names an older server at once', () {
        api.failures.add(
          'private post-quantum discovery failed: incompatible server',
        );
        ledger((async) {
          expect(
            privateDiscoveryFailure(c.read(provider).error),
            PrivateDiscoveryFailure.incompatible,
          );
        });
      });

      test('a scan still running is waited for, not counted', () {
        api.failures.addAll(
          List.filled(5, 'wallet scan changed during discovery'),
        );
        ledger((async) {
          for (var asked = 1; asked <= 5; asked++) {
            expect(api.calls, asked);
            expectSyncing();
            async.elapse(delay * 3);
            expect(api.calls, asked);
            completeSync(async);
          }
          expect(c.read(provider).value, 'tutest-disposable');
        });
      });

      test('keys only the device has are asked for by a tap', () {
        api.addressMissing = true;
        ledger((async) {
          expect(
            c.read(provider).error,
            isA<HardwareAddressPreparationRequired>(),
          );
          completeSync(async);
          expect(
            c.read(provider).error,
            isA<HardwareAddressPreparationRequired>(),
          );
          expect(api.calls, 1);
        });
      });

      test('public discovery is still left to the sync', () {
        ledger((async) {
          expectSyncing();
          completeSync(async);
          async.elapse(delay * 3);
          expectSyncing();
          expect(api.calls, 0);
        }, privateQueries: false);
      });
    });

    test('waiting for the server does not hold up a reset', () {
      api.failures.add(pending);
      receive((async) {
        expect(c.read(provider).isLoading, isTrue);
        final lifecycle = c.read(quantumSafeOperationLifecycleProvider);
        var drained = false;
        lifecycle.quiesceAndDrain().then((_) => drained = true);
        async.flushMicrotasks();
        expect(drained, isTrue);
        expect(api.pauses, isEmpty);
        lifecycle.resume();
      });
    });

    test('Receive reports an older server without asking it again', () {
      api.failures.add(
        'private post-quantum discovery failed: incompatible server',
      );
      receive((async) {
        expect(
          privateDiscoveryFailure(c.read(provider).error),
          PrivateDiscoveryFailure.incompatible,
        );
        async.elapse(delay * 3);
        expect(api.calls, 1);
      });
    });
  });

  test(
    'Keystone Receive retries a failed load and keeps its key request',
    () async {
      (c.read(accountProvider.notifier) as _Accounts).hardware(
        HardwareSignerKind.keystone,
      );
      api.storedKey = true;
      api.keysMissing = true;
      api.gate = Completer<bool>();
      final provider = bonsaiReceiveAddressProvider('a');
      final subscription = c.listen(provider, (_, _) {});
      addTearDown(subscription.close);
      await api.started.future;
      api.gate!.completeError(StateError('offline'));
      await Future<void>.delayed(Duration.zero);
      expect(c.read(provider).error, isStateError);
      (c.read(syncProvider.notifier) as FakeSyncNotifier)
          .reportFollowupUpdated();
      await Future<void>.delayed(Duration.zero);
      expect(c.read(provider).error, isA<KeystoneBonsaiKeysNeeded>());
      final sync = c.read(syncProvider.notifier) as FakeSyncNotifier;
      sync.emit(SyncState(accountUuid: 'a', isSyncing: true));
      sync.emit(SyncState(accountUuid: 'a', isSyncComplete: true));
      await Future<void>.delayed(Duration.zero);
      sync.reportFollowupUpdated();
      await Future<void>.delayed(Duration.zero);
      expect(api.calls, 2, reason: 'Only sharing keys can unblock discovery');
      c.read(quantumSafeDiscoveryRevisionProvider.notifier).updated();
      await Future<void>.delayed(Duration.zero);
      expect(c.read(provider).error, isA<KeystoneBonsaiKeysNeeded>());
      api.cachedAddress = 'ready';
      sync.reportFollowupUpdated();
      await Future<void>.delayed(Duration.zero);
      expect(c.read(provider).requireValue, 'ready');
    },
  );
}

class _CatchUp extends FakeSyncNotifier {
  _CatchUp() : super(SyncState(accountUuid: 'a'));

  final followupsAllowed = <bool>[];

  @override
  Future<void> waitForAuthoritativeSpendable({
    required String accountUuid,
    Duration timeout = const Duration(seconds: 30),
    bool requireScanComplete = false,
    bool allowFollowup = false,
  }) async => followupsAllowed.add(allowFollowup);
}

class _PendingScan extends FakeSyncNotifier {
  _PendingScan() : super(SyncState(accountUuid: 'a', isSyncing: true));

  final scan = Completer<void>();
  int waits = 0;

  @override
  Future<void> waitForAuthoritativeSpendable({
    required String accountUuid,
    Duration timeout = const Duration(seconds: 30),
    bool requireScanComplete = false,
    bool allowFollowup = false,
  }) {
    expect(accountUuid, 'a');
    expect(requireScanComplete, isTrue);
    waits++;
    return scan.future;
  }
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
          zip32AccountIndex: 0,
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
  late String deviceName, deviceVersion;
  int deviceReads = 0, refills = 0;
  bool connected = false;
  int calls = 0, secretCalls = 0, addressCalls = 0;
  final networks = <String>[];

  final pauses = <bool>[];

  @override
  void crateApiSyncPausePrivatePostQuantumDiscovery({required bool paused}) =>
      pauses.add(paused);

  /// Errors the next discoveries end with, before any succeeds.
  final failures = <String>[];
  int keyRequests = 0;

  @override
  Future<Uint8List?> crateApiSyncBonsaiKeystoneKeyRequest({
    required String dbPath,
    required String network,
    required String lightwalletdUrl,
    required String accountUuid,
  }) async {
    keyRequests++;
    if (failures.isNotEmpty) throw StateError(failures.removeAt(0));
    return null;
  }

  bool storedKey = false;
  String? cachedAddress;
  int cachedReads = 0;
  bool failCachedRead = false;
  bool keysMissing = false;
  Completer<String?>? cachedReadGate;
  Completer<void> cachedReadStarted = Completer<void>();
  Completer<bool>? gate;
  Completer<String?>? addressGate;
  bool addressMissing = false;
  Completer<void> started = Completer<void>(),
      addressStarted = Completer<void>();
  void reset() {
    deviceName = 'Zcash Test';
    deviceVersion = '3.12.1';
    deviceReads = refills = 0;
    connected = false;
    storedKey = false;
    networks.clear();
    failures.clear();
    keyRequests = 0;
    pauses.clear();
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
    addressMissing = false;
    started = Completer<void>();
    addressStarted = Completer<void>();
  }

  @override
  Future<LedgerDeviceApp> crateApiLedgerLedgerDeviceApp() async {
    deviceReads++;
    if (!connected) throw StateError('No Ledger device');
    return LedgerDeviceApp(appName: deviceName, appVersion: deviceVersion);
  }

  @override
  Future<bool> crateApiLedgerLedgerBonsaiRefresh({
    required String dbPath,
    required String network,
    required String lightwalletdUrl,
    required String accountUuid,
    required String appVersion,
  }) async {
    expect(appVersion, '3.12.1');
    expect(accountUuid, 'a');
    refills++;
    return true;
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
    if (failures.isNotEmpty) throw failures.removeAt(0);
    if (mnemonicBytes != null || password != null) {
      secretCalls++;
      return true;
    }
    return calls == 1 && gate != null ? gate!.future : !keysMissing;
  }

  @override
  Future<bool> crateApiWalletHasHardwareReceiveKey({
    required String dbPath,
    required String accountUuid,
  }) async => storedKey;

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
    if (addressMissing) return null;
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
