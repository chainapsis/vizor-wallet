import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zcash_wallet/src/app_bootstrap.dart';
import 'package:zcash_wallet/src/core/config/rpc_endpoint_config.dart';
import 'package:zcash_wallet/src/core/l10n/app_language.dart';
import 'package:zcash_wallet/src/core/storage/app_secure_store.dart';
import 'package:zcash_wallet/src/core/storage/linux_keyring_coordinator.dart';
import 'package:zcash_wallet/src/core/storage/wallet_paths.dart';
import 'package:zcash_wallet/src/core/theme/app_theme.dart';
import 'package:zcash_wallet/src/features/onboarding/create/customise_account_screen.dart';
import 'package:zcash_wallet/src/features/onboarding/import/import_wallet_birthday_screen.dart';
import 'package:zcash_wallet/src/features/onboarding/import/restore_discovery_attempt.dart';
import 'package:zcash_wallet/src/features/onboarding/shared/onboarding_flow_args.dart';
import 'package:zcash_wallet/src/providers/account_provider.dart';
import 'package:zcash_wallet/src/providers/rpc_endpoint_failover_provider.dart';
import 'package:zcash_wallet/src/rust/api/restore.dart';
import 'package:zcash_wallet/src/rust/api/wallet.dart' as rust;
import 'package:zcash_wallet/src/rust/frb_generated.dart';
import '../support/app_test_fonts.dart';

// Opt in after `cargo build --manifest-path rust/Cargo.toml --lib`:
// VIZOR_RESTORE_NATIVE_LIBRARY=$PWD/rust/target/debug/librust_lib_zcash_wallet.dylib
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final library = Platform.environment['VIZOR_RESTORE_NATIVE_LIBRARY'];
  setUpAll(() async {
    if (library == null) return;
    await RustLib.init(externalLibrary: ExternalLibrary.open(library));
    await loadAppTestFonts();
  });
  tearDownAll(() async {
    if (library != null) RustLib.dispose();
  });

  testWidgets(
    'all network checks fail, Skip customises and saves only account zero in a real DB',
    (tester) async {
      final directory = (await tester.runAsync(
        () => Directory.systemTemp.createTemp('vizor-restore-offline-'),
      ))!;
      addTearDown(() => directory.delete(recursive: true));
      SharedPreferences.setMockInitialValues({});
      FlutterSecureStorage.setMockInitialValues({});
      final coordinator = LinuxKeyringCoordinator.testing(enabled: false);
      addTearDown(coordinator.dispose);
      final store = AppSecureStore.testing(
        storage: const FlutterSecureStorage(),
        enforceSessionGeneration: false,
        encodeLinuxKeyringValues: false,
      );
      store.setSessionPassword('Testpass1!');
      addTearDown(store.clearSessionPassword);
      const pathChannel = MethodChannel('plugins.flutter.io/path_provider');
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        pathChannel,
        (_) async => directory.path,
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          pathChannel,
          null,
        ),
      );
      await tester.binding.setSurfaceSize(const Size(1512, 982));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      late ProviderContainer container;
      late GoRouter router;
      router = GoRouter(
        initialLocation: '/import/birthday',
        routes: [
          GoRoute(path: '/import', builder: (_, _) => const Text('seed route')),
          GoRoute(
            path: '/import/birthday',
            builder: (_, _) => const ImportWalletBirthdayScreen(
              args: ImportBirthdayArgs(
                mnemonic:
                    'abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon about',
                initialBirthdayHeight: 2500000,
              ),
            ),
          ),
          GoRoute(
            path: '/import/customise-account',
            builder: (_, state) {
              final args = state.extra as CustomiseAccountArgs;
              return CustomiseAccountScreen(
                args: args,
                onFinish: (name, picture) async {
                  await container
                      .read(accountProvider.notifier)
                      .importAccount(
                        mnemonic: args.setupArgs.mnemonic!,
                        birthdayHeight: args.setupArgs.importBirthdayHeight,
                        bip39Passphrase: args.setupArgs.bip39Passphrase,
                        name: name,
                        profilePictureId: picture,
                        additionalAccountIndices:
                            args.setupArgs.selectedAdditionalAccountIndices,
                      );
                  router.go('/saved');
                },
              );
            },
          ),
          GoRoute(
            path: '/saved',
            builder: (_, _) => const Text('saved offline'),
          ),
        ],
      );
      addTearDown(router.dispose);
      final failover = _OfflineEndpoints();
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            appBootstrapProvider.overrideWithValue(AppBootstrapState.empty),
            accountProvider.overrideWith(
              () => AccountNotifier.testing(store: store),
            ),
            linuxKeyringCoordinatorProvider.overrideWithValue(coordinator),
            rpcEndpointFailoverProvider.overrideWith(() => failover),
          ],
          child: MaterialApp.router(
            localizationsDelegates: appLocalizationsDelegates,
            routerConfig: router,
            builder: (_, child) => AppTheme(
              data: AppThemeData.light,
              child: Material(child: child!),
            ),
          ),
        ),
      );
      container = ProviderScope.containerOf(
        tester.element(find.byType(ImportWalletBirthdayScreen)),
      );
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('import_birthday_submit_button')),
      );
      await tester.pumpAndSettle();
      for (
        var i = 0;
        i < 50 &&
            find
                .byKey(const ValueKey('restore_discovery_skip'))
                .evaluate()
                .isEmpty;
        i++
      ) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
        await tester.pump();
      }
      expect(
        find.byKey(const ValueKey('restore_discovery_skip')),
        findsOneWidget,
      );
      expect(failover.calls, 1);
      await tester.tap(find.byKey(const ValueKey('restore_discovery_skip')));
      await tester.pumpAndSettle();
      expect(find.byType(CustomiseAccountScreen), findsOneWidget);
      await tester.enterText(
        find.byKey(const ValueKey('customise_account_name_field')),
        'Offline recovery',
      );
      await tester.pump();
      await tester.tap(
        find.byKey(const ValueKey('customise_account_finish_button')),
      );
      // Native FFI workers need real event-loop time, outside FakeAsync.
      for (
        var i = 0;
        i < 50 && find.text('saved offline').evaluate().isEmpty;
        i++
      ) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 100)),
        );
        await tester.pump();
      }
      await tester.pumpAndSettle();
      expect(find.text('saved offline'), findsOneWidget);
      expect(failover.calls, 1);
      final accounts = container.read(accountProvider).requireValue.accounts;
      expect(accounts, hasLength(1));
      expect(accounts.single.zip32AccountIndex, 0);
      expect(accounts.single.name, 'Offline recovery');
      await tester.runAsync(() async {
        final db = await getWalletDbPath();
        expect(db.startsWith(directory.path), isTrue);
        final persisted = await rust.listAccounts(dbPath: db, network: 'main');
        expect(persisted, hasLength(1));
        final secure = await const FlutterSecureStorage().readAll();
        expect(
          secure.containsKey('zcash_account_mnemonic_${accounts.single.uuid}'),
          isTrue,
        );
      });
      expect(tester.takeException(), isNull);
    },
    skip: library == null,
  );
}

class _OfflineEndpoints extends RpcEndpointFailoverNotifier {
  var calls = 0;
  @override
  RpcEndpointFailoverState build() {
    final endpoint = defaultRpcEndpointConfig('main');
    return RpcEndpointFailoverState(
      primary: endpoint,
      current: endpoint,
      fallbackCandidates: const [],
    );
  }

  @override
  Future<T> runWithRestoreEndpointFallback<T>({
    required RestoreDiscoveryAttempt attempt,
    required String operation,
    required Future<T> Function(RpcEndpointConfig) action,
    required bool Function(Object) shouldFallback,
  }) async {
    calls++;
    throw const RestoreDiscoveryException(RestoreDiscoveryFailure.connection);
  }
}
