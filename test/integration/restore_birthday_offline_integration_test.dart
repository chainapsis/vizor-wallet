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
import 'package:zcash_wallet/src/core/storage/wallet_paths.dart';
import 'package:zcash_wallet/src/core/theme/app_theme.dart';
import 'package:zcash_wallet/src/features/onboarding/create/customise_account_screen.dart';
import 'package:zcash_wallet/src/features/onboarding/import/import_wallet_birthday_screen.dart';
import 'package:zcash_wallet/src/features/onboarding/shared/onboarding_flow_args.dart';
import 'package:zcash_wallet/src/providers/account_provider.dart';
import 'package:zcash_wallet/src/rust/api/sync.dart' as rust_sync;
import 'package:zcash_wallet/src/rust/api/restore.dart' as restore;
import 'package:zcash_wallet/src/rust/api/wallet.dart' as rust;
import 'package:zcash_wallet/src/rust/frb_generated.dart';
import '../support/app_test_fonts.dart';

// Skipped by default because this test requires a matching host-built native library.
// No public server is used: only a refused localhost port and a temporary wallet DB.
// Opt in after `cargo build --manifest-path rust/Cargo.toml --lib`:
// VIZOR_RESTORE_NATIVE_LIBRARY="$PWD/rust/target/debug/librust_lib_zcash_wallet.dylib" \
//   fvm flutter test test/integration/restore_birthday_offline_integration_test.dart
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final library = Platform.environment['VIZOR_RESTORE_NATIVE_LIBRARY'];
  setUpAll(() async {
    if (library == null) return;
    await RustLib.init(externalLibrary: ExternalLibrary.open(library));
    rust_sync.setEnhancePirEnabled(enabled: false);
    rust_sync.setEnhancePirPreferenceConfirmed(confirmed: true);
    await loadAppTestFonts();
  });
  tearDownAll(() async {
    if (library != null) RustLib.dispose();
  });

  testWidgets(
    'refused localhost discovery through real failover and Rust lets Skip save account zero',
    (tester) async {
      final directory = (await tester.runAsync(
        () => Directory.systemTemp.createTemp('vizor-restore-offline-'),
      ))!;
      addTearDown(() => directory.delete(recursive: true));
      SharedPreferences.setMockInitialValues({});
      FlutterSecureStorage.setMockInitialValues({});
      final store = AppSecureStore.instance;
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
      final socket = (await tester.runAsync(
        () => ServerSocket.bind(InternetAddress.loopbackIPv4, 0),
      ))!;
      final port = socket.port;
      await tester.runAsync(socket.close);
      final endpoint = RpcEndpointConfig(
        networkName: 'main',
        lightwalletdUrl: 'http://127.0.0.1:$port',
        presetId: kCustomRpcEndpointPresetId,
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            appBootstrapProvider.overrideWithValue(
              AppBootstrapState(
                initialLocation: '/import/birthday',
                initialAccountState: const AccountState(),
                initialSyncSnapshot: AppSyncSnapshot.empty,
                network: 'main',
                rpcEndpointConfig: endpoint,
                themeMode: ThemeMode.light,
                privacyModeEnabled: false,
                isPasswordConfigured: true,
                isUnlocked: true,
                passwordRotationRecoveryFailed: false,
              ),
            ),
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

      final accounts = container.read(accountProvider).requireValue.accounts;
      expect(accounts, hasLength(1));
      expect(accounts.single.zip32AccountIndex, 0);
      expect(accounts.single.name, 'Offline recovery');
      await tester.runAsync(() async {
        final db = await getWalletDbPath();
        expect(db.startsWith(directory.path), isTrue);
        final persisted = await rust.listAccounts(dbPath: db, network: 'main');
        expect(persisted, hasLength(1));
        // Re-importing the same phrase must retain the native account-zero
        // context even when the endpoint fails before discovery can finish.
        final attempt = restore.beginRestoreDiscovery(tor: false);
        try {
          final reimport = await restore.discoverRestoreAccounts(
            attemptId: attempt,
            mnemonic:
                'abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon about',
            bip39Passphrase: '',
            birthdayHeight: BigInt.from(2500000),
            network: 'main',
            dbPath: db,
            lightwalletdUrl: endpoint.normalizedLightwalletdUrl,
            isFirstWalletAccount: false,
          );
          expect(reimport.failure, restore.RestoreDiscoveryFailure.connection);
          expect(reimport.primaryAccountAlreadyExists, isTrue);
        } finally {
          restore.cancelRestoreDiscovery(attemptId: attempt);
        }

        final secure = await const FlutterSecureStorage().readAll();
        expect(
          secure.containsKey('zcash_account_mnemonic_${accounts.single.uuid}'),
          isTrue,
        );
        expect(
          secure['zcash_account_mnemonic_${accounts.single.uuid}'],
          isNot(contains('abandon abandon')),
        );
      });
      expect(tester.takeException(), isNull);
    },
    skip: library == null,
  );
}
