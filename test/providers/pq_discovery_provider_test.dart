import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zcash_wallet/app.dart';
import 'package:zcash_wallet/src/app_bootstrap.dart';
import 'package:zcash_wallet/src/core/storage/app_secure_store.dart';
import 'package:zcash_wallet/src/providers/pq_discovery_provider.dart';
import 'package:zcash_wallet/src/providers/sync_provider.dart';
import 'package:zcash_wallet/src/rust/api/sync.dart' show ApiPqDiscoveryStatus;

import '../fakes/controlled_privacy_store.dart';

class _Sync extends SyncNotifier {
  int restarts = 0;

  @override
  Future<SyncState> build() async => SyncState();

  @override
  Future<void> restartSync() async => restarts++;
}

AppBootstrapState _bootstrap(PqDiscoveryMode saved) {
  final base = AppBootstrapState.empty;
  return AppBootstrapState(
    initialLocation: '/home',
    initialAccountState: base.initialAccountState,
    initialSyncSnapshot: base.initialSyncSnapshot,
    network: 'test',
    rpcEndpointConfig: base.rpcEndpointConfig,
    themeMode: ThemeMode.system,
    privacyModeEnabled: false,
    isPasswordConfigured: true,
    isUnlocked: true,
    passwordRotationRecoveryFailed: false,
    pqDiscoveryMode: saved,
  );
}

class _Fixture {
  _Fixture({
    PqDiscoveryMode saved = PqDiscoveryMode.scanning,
    bool available = true,
  }) {
    container = ProviderContainer(
      overrides: [
        appBootstrapProvider.overrideWithValue(_bootstrap(saved)),
        pqDiscoveryAvailableProvider.overrideWithValue(available),
        pqDiscoverySinkProvider.overrideWithValue(applied.add),
        pqDiscoveryStatusReaderProvider.overrideWithValue(() => status),
        pqDiscoveryProvider.overrideWith(
          () => PqDiscoveryNotifier.testing(store: store),
        ),
        syncProvider.overrideWith(() => sync),
      ],
    );
    addTearDown(container.dispose);
  }

  final store = ControlledPrivacyStore();
  final applied = <PqDiscoveryMode>[];
  final sync = _Sync();
  var status = const ApiPqDiscoveryStatus(failed: false, differences: 0);
  late final ProviderContainer container;

  PqDiscoveryMode get mode => container.read(pqDiscoveryProvider);
  PqDiscoveryNotifier get notifier =>
      container.read(pqDiscoveryProvider.notifier);
  PqDiscoveryNotice? get notice {
    container.invalidate(pqDiscoveryNoticeProvider);
    return container.read(pqDiscoveryNoticeProvider);
  }
}

void main() {
  test('a normal launch gives the sync the saved mode', () async {
    for (final mode in PqDiscoveryMode.values) {
      final steps = <Object>[];
      await buildProductionZcashWalletApp(
        loadBootstrap: () async => _bootstrap(mode),
        applyPrivacyPolicy: (_) async => steps.add('privacy'),
        applyDiscoveryMode: steps.add,
      );
      expect(steps, ['privacy', mode]);
    }
  });

  test('only PIR stops scanning and asks senders for tags', () {
    expect(
      [
        for (final mode in PqDiscoveryMode.values)
          (mode.scanningEnabled, mode.pirEnabled, mode.requestDiscoveryTags),
      ],
      [(true, false, false), (false, true, true), (true, true, false)],
    );
  });

  test('anything unknown in storage means scanning', () {
    expect(PqDiscoveryMode.decode(null), PqDiscoveryMode.scanning);
    expect(PqDiscoveryMode.decode('other'), PqDiscoveryMode.scanning);
    for (final mode in PqDiscoveryMode.values) {
      expect(PqDiscoveryMode.decode(mode.name), mode);
    }
  });

  test('a choice is saved, applied and synced', () async {
    final f = _Fixture();
    await f.notifier.set(PqDiscoveryMode.pir);
    expect(f.mode, PqDiscoveryMode.pir);
    expect(f.store.values, {kPqDiscoveryModeKey: 'pir'});
    expect(f.applied, [PqDiscoveryMode.pir]);
    expect(f.sync.restarts, 1);
    // The same choice again does nothing.
    await f.notifier.set(PqDiscoveryMode.pir);
    expect(f.sync.restarts, 1);
  });

  test('a choice that cannot be saved changes nothing', () async {
    final f = _Fixture()..store.failWrites = true;
    await expectLater(
      f.notifier.set(PqDiscoveryMode.pir),
      throwsA(isA<StateError>()),
    );
    expect(f.mode, PqDiscoveryMode.scanning);
    expect(f.applied, isEmpty);
    expect(f.sync.restarts, 0);
  });

  test('a wallet reset returns to scanning', () {
    final f = _Fixture(saved: PqDiscoveryMode.pir);
    expect(f.mode, PqDiscoveryMode.pir);
    f.notifier.clearAfterWalletReset();
    expect(f.mode, PqDiscoveryMode.scanning);
    expect(f.applied, [PqDiscoveryMode.scanning]);
  });

  test('networks without PQ payments always scan', () async {
    final f = _Fixture(saved: PqDiscoveryMode.pir, available: false);
    expect(f.mode, PqDiscoveryMode.scanning);
    await f.notifier.set(PqDiscoveryMode.both);
    expect(f.mode, PqDiscoveryMode.scanning);
    expect(f.store.writes, isEmpty);
  });

  test('a failed lookup is reported by what it means for the mode', () {
    const failed = ApiPqDiscoveryStatus(failed: true, differences: 0);
    final scanning = _Fixture()..status = failed;
    expect(scanning.notice, isNull);
    final pir = _Fixture(saved: PqDiscoveryMode.pir);
    expect(pir.notice, isNull);
    pir.status = failed;
    expect(pir.notice, PqDiscoveryNotice.incomplete);
    final both = _Fixture(saved: PqDiscoveryMode.both)..status = failed;
    expect(both.notice, PqDiscoveryNotice.notCompared);
    both.status = const ApiPqDiscoveryStatus(failed: false, differences: 2);
    expect(both.notice, PqDiscoveryNotice.differs);
  });
}
