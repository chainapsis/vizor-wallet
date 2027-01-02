import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:zcash_wallet/app.dart';
import 'package:zcash_wallet/src/providers/account_models.dart';
import 'package:zcash_wallet/src/app_bootstrap.dart';
import 'package:zcash_wallet/src/core/config/network_config.dart';
import 'package:zcash_wallet/src/core/storage/app_secure_store.dart';
import 'package:zcash_wallet/src/providers/pq_discovery_provider.dart';
import 'package:zcash_wallet/src/providers/receive_address_provider.dart';
import 'package:zcash_wallet/src/providers/sync_provider.dart';
import 'package:zcash_wallet/src/rust/api/sync.dart' show ApiPqDiscoveryStatus;

import 'package:zcash_wallet/src/core/l10n/app_language.dart';
import 'package:zcash_wallet/src/core/theme/app_theme.dart';
import 'package:zcash_wallet/src/core/widgets/app_button.dart';
import 'package:zcash_wallet/src/features/settings/widgets/pq_discovery_setting.dart';

import '../fakes/controlled_privacy_store.dart';

class _Sync extends SyncNotifier {
  int restarts = 0;
  int scannedHeight = 0;

  @override
  Future<SyncState> build() async => SyncState(scannedHeight: scannedHeight);

  @override
  Future<void> restartSync() async => restarts++;
}

AppBootstrapState _bootstrap(PqDiscoveryMode? saved, {bool unlocked = true}) {
  final base = AppBootstrapState.empty;
  return AppBootstrapState(
    initialLocation: '/home',
    initialAccountState: const AccountState(
      accounts: [AccountInfo(uuid: 'wallet', name: 'Wallet', order: 0)],
      activeAccountUuid: 'wallet',
      activeAddress: 'u1test',
    ),
    initialSyncSnapshot: base.initialSyncSnapshot,
    network: 'test',
    rpcEndpointConfig: base.rpcEndpointConfig,
    themeMode: ThemeMode.system,
    privacyModeEnabled: false,
    isPasswordConfigured: true,
    isUnlocked: unlocked,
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

  test('only PIR stops scanning, and only Scanning asks for no tags', () {
    expect(
      [
        for (final mode in PqDiscoveryMode.values)
          (mode.scanningEnabled, mode.pirEnabled, mode.requestDiscoveryTags),
      ],
      [(true, false, false), (false, true, true), (true, true, true)],
    );
  });

  test('only NU9 devnet builds with the flag offer the choice', () {
    for (final network in ['', 'test']) {
      expect(
        supportsPqDiscovery(network, enabled: true, nu9Devnet: true),
        isTrue,
      );
      expect(
        supportsPqDiscovery(network, enabled: false, nu9Devnet: true),
        isFalse,
      );
      expect(
        supportsPqDiscovery(network, enabled: true, nu9Devnet: false),
        isFalse,
      );
    }
    for (final network in ['main', 'regtest']) {
      expect(
        supportsPqDiscovery(network, enabled: true, nu9Devnet: true),
        isFalse,
      );
    }
  });

  // The defines of the test run decide which of the two this is. See
  // VIZOR_PQ_DISCOVERY in AGENTS.md.
  test(
    'this build follows its flag from the saved choice to the sync',
    () async {
      const offered =
          bool.fromEnvironment('VIZOR_PQ_DISCOVERY') && kZcashNu9Devnet;
      final store = ControlledPrivacyStore();
      store.values[kPqDiscoveryModeKey] = 'pir';
      final mode = await readPqDiscoveryMode(
        store,
        supported: supportsPqDiscovery('test'),
      );
      final applied = <PqDiscoveryMode>[];
      await buildProductionZcashWalletApp(
        loadBootstrap: () async => _bootstrap(mode),
        applyPrivacyPolicy: (_) async {},
        applyDiscoveryMode: applied.add,
      );
      expect(applied, [
        offered ? PqDiscoveryMode.pir : PqDiscoveryMode.scanning,
      ]);

      final reads = <bool>[];
      final container = ProviderContainer(
        overrides: [
          // Another build may also hand over the choice itself.
          appBootstrapProvider.overrideWithValue(
            _bootstrap(PqDiscoveryMode.pir),
          ),
          syncProvider.overrideWith(_Sync.new),
          hybridReceiveAddressAvailableProvider.overrideWithValue(true),
          hybridReceiveAddressReaderProvider.overrideWithValue((
            _, {
            required requestDiscoveryTags,
          }) async {
            reads.add(requestDiscoveryTags);
            return 'address';
          }),
        ],
      );
      addTearDown(container.dispose);
      expect(container.read(pqDiscoveryAvailableProvider), offered);
      expect(container.read(pqDiscoveryProvider), applied.single);
      container.listen(hybridReceiveAddressProvider('wallet'), (_, _) {});
      await container.read(hybridReceiveAddressProvider('wallet').future);
      expect(reads, everyElement(offered));
      expect(reads, isNotEmpty);

      expect(store.values, {kPqDiscoveryModeKey: 'pir'});
      expect(store.writes, isEmpty);
    },
  );

  test('a build that does not offer the choice never reads it', () async {
    final store = ControlledPrivacyStore();
    store.values[kPqDiscoveryModeKey] = 'pir';
    // Not even a broken store then stops the sync to ask for a choice.
    store.beforeOperation = (_) async => throw StateError('read failed');
    expect(
      await readPqDiscoveryMode(store, supported: false),
      PqDiscoveryMode.scanning,
    );
    expect(store.values, {kPqDiscoveryModeKey: 'pir'});
  });

  test('only a missing choice defaults to scanning', () {
    expect(PqDiscoveryMode.decode(null), PqDiscoveryMode.scanning);
    expect(PqDiscoveryMode.decode('other'), isNull);
    expect(PqDiscoveryMode.decode(''), isNull);
    for (final mode in PqDiscoveryMode.values) {
      expect(PqDiscoveryMode.decode(mode.name), mode);
    }
  });

  test('a failed read leaves PIR untouched and a retry restores it', () async {
    final store = ControlledPrivacyStore();
    expect(
      await readPqDiscoveryMode(store, supported: true),
      PqDiscoveryMode.scanning,
    );
    store.values[kPqDiscoveryModeKey] = 'pir';
    store.beforeOperation = (_) async => throw StateError('read failed');
    expect(await readPqDiscoveryMode(store, supported: true), isNull);
    expect(store.writes, isEmpty);
    store.beforeOperation = null;
    expect(
      await readPqDiscoveryMode(store, supported: true),
      PqDiscoveryMode.pir,
    );
  });

  test(
    'unresolved or blocked startup cannot apply a mode or start sync',
    () async {
      for (final boot in [
        _bootstrap(null),
        AppBootstrapState.blocked(
          failureKind: AppBootstrapFailureKind.secureStorageUnavailable,
          failureMessage: 'locked',
        ),
      ]) {
        final applied = <PqDiscoveryMode>[];
        await buildProductionZcashWalletApp(
          loadBootstrap: () async => boot,
          applyPrivacyPolicy: (_) async {},
          applyDiscoveryMode: applied.add,
        );
        expect(applied, isEmpty);
        final container = ProviderContainer(
          overrides: [appBootstrapProvider.overrideWithValue(boot)],
        );
        addTearDown(container.dispose);
        await container.read(syncProvider.future);
        container.read(syncProvider.notifier).startSync();
        expect(container.read(syncProvider).requireValue.isSyncing, isFalse);
      }
    },
  );

  for (final unlocked in [false, true]) {
    testWidgets(
      'discovery choice respects the wallet lock (unlocked=$unlocked)',
      (tester) async {
        final boot = _bootstrap(null, unlocked: unlocked);
        final routes = Provider<GoRouter>((ref) {
          final router = GoRouter(
            initialLocation: unlocked ? '/home' : '/pq-discovery-choice',
            redirect: (_, state) =>
                appRedirect(ref: ref, bootstrap: boot, state: state),
            routes: [
              ...appAuthRoutes(
                ref,
                boot,
                unlockScreen: const Text('Unlock first'),
              ),
              GoRoute(path: '/home', builder: (_, _) => const Text('Wallet')),
            ],
          );
          ref.onDispose(router.dispose);
          return router;
        });
        final container = ProviderContainer(
          overrides: [appBootstrapProvider.overrideWithValue(boot)],
        );
        addTearDown(container.dispose);
        await tester.pumpWidget(
          AppTheme(
            data: AppThemeData.light,
            child: MaterialApp.router(
              localizationsDelegates: appLocalizationsDelegates,
              routerConfig: container.read(routes),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(
          find.byType(PqDiscoveryChoiceScreen),
          unlocked ? findsOneWidget : findsNothing,
        );
        expect(
          find.text('Unlock first'),
          unlocked ? findsNothing : findsOneWidget,
        );
      },
    );
  }

  testWidgets('recovery requires an explicit mode and confirmation', (
    tester,
  ) async {
    final choices = <PqDiscoveryMode>[];
    var retries = 0;
    var failSave = true;
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: appLocalizationsDelegates,
        home: AppTheme(
          data: AppThemeData.light,
          child: PqDiscoveryChoiceScreen(
            onRetry: () async {
              retries++;
            },
            onSave: (mode) async {
              if (failSave) throw StateError('write failed');
              choices.add(mode);
            },
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final update = find.byKey(const ValueKey('pq_discovery_update'));
    expect(tester.widget<AppButton>(update).onPressed, isNull);
    final retry = find.text('Retry');
    await tester.ensureVisible(retry);
    await tester.tap(retry);
    await tester.pumpAndSettle();
    expect(retries, 1);
    expect(choices, isEmpty);
    final scanning = find.byKey(const ValueKey('pq_discovery_option_scanning'));
    await tester.ensureVisible(scanning);
    await tester.tap(scanning);
    await tester.pumpAndSettle();
    expect(choices, isEmpty);
    await tester.ensureVisible(update);
    await tester.tap(update);
    await tester.pumpAndSettle();
    expect(choices, isEmpty);
    expect(find.text("Couldn't update PQ payment discovery."), findsOneWidget);
    failSave = false;
    await tester.ensureVisible(update);
    await tester.tap(update);
    await tester.pumpAndSettle();
    expect(choices, [PqDiscoveryMode.scanning]);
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

  test(
    'a server that lacks recent blocks is reported in PIR mode only',
    () async {
      const searched = ApiPqDiscoveryStatus(
        searchedTo: 1000,
        failed: false,
        differences: 0,
      );
      Future<PqDiscoveryNotice?> notice(
        PqDiscoveryMode mode,
        int scanned,
      ) async {
        final fixture = _Fixture(saved: mode)
          ..status = searched
          ..sync.scannedHeight = scanned;
        await fixture.container.read(syncProvider.future);
        return fixture.notice;
      }

      const pir = PqDiscoveryMode.pir;
      // The wallet is still catching up, or the server is as close as it usually is.
      for (final scanned in [0, 1000, 1000 + kPqDiscoveryAllowedLag]) {
        expect(await notice(pir, scanned), isNull);
      }
      const late = 1001 + kPqDiscoveryAllowedLag;
      expect(await notice(pir, late), PqDiscoveryNotice.behind);
      // Scanning covers what the server lacks.
      expect(await notice(PqDiscoveryMode.both, late), isNull);
      expect(await notice(PqDiscoveryMode.scanning, late), isNull);
    },
  );

  test('the notice goes away when the server catches up', () async {
    final pir = _Fixture(saved: PqDiscoveryMode.pir)
      ..sync.scannedHeight = 1100
      ..status = const ApiPqDiscoveryStatus(
        searchedTo: 1000,
        failed: false,
        differences: 0,
      );
    await pir.container.read(syncProvider.future);
    expect(pir.notice, PqDiscoveryNotice.behind);
    pir.status = const ApiPqDiscoveryStatus(
      searchedTo: 1098,
      failed: false,
      differences: 0,
    );
    expect(pir.notice, isNull);
  });
}
