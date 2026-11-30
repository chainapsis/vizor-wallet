import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zcash_wallet/src/app_bootstrap.dart';
import 'package:zcash_wallet/src/core/config/rpc_endpoint_config.dart';
import 'package:zcash_wallet/src/core/l10n/app_language.dart';
import 'package:zcash_wallet/src/core/navigation/app_route_predicates.dart';
import 'package:zcash_wallet/src/core/storage/wallet_balance_cache.dart';
import 'package:zcash_wallet/src/rust/api/sync.dart' as rust_sync;
import 'package:zcash_wallet/src/core/storage/app_secure_store.dart';
import 'package:zcash_wallet/src/core/storage/ios_keychain_wallet_recovery.dart';
import 'package:zcash_wallet/src/providers/account_models.dart';
import 'package:zcash_wallet/src/providers/network_privacy_provider.dart';
import 'package:zcash_wallet/src/rust/api/wallet.dart' as rust_wallet;
import 'package:zcash_wallet/src/rust/frb_generated.dart';
import 'package:zcash_wallet/src/rust/network_privacy.dart';

const _verifierKey = 'zcash_password_verifier';
const _verifierSaltKey = 'zcash_password_verifier_salt';
const _journal = 'encrypted-gift-setup-journal';
const _dbName = 'gift-bootstrap-test.db';
const _iosWalletResetPendingKey = 'zcash_ios_wallet_reset_pending_v1';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final rust = _BootstrapRustApi();
  setUpAll(() => RustLib.initMock(api: rust));
  tearDownAll(RustLib.dispose);

  late Directory support;
  late File database;
  late _FailingStorage backend;
  late AppSecureStore storage;

  setUp(() async {
    rust.reset();
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({
      kWalletDbNameKey: _dbName,
      _verifierKey: 'password-verifier',
      _verifierSaltKey: 'password-salt',
      kPendingAccountMnemonicStorageKey: _journal,
      kGiftWalletSetupStartedStorageKey: 'true',
      kThemeModeKey: 'dark',
    });
    AppSecureStore.instance.clearSessionPassword();
    backend = _FailingStorage();
    storage = AppSecureStore.testing(storage: backend);
    support = await Directory.systemTemp.createTemp('vizor-gift-bootstrap-');
    database = File('${support.path}/$_dbName');
    addTearDown(() => support.delete(recursive: true));
    const pathProvider = MethodChannel('plugins.flutter.io/path_provider');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(pathProvider, (_) async => support.path);
    addTearDown(
      () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(pathProvider, null),
    );
  });

  Future<AppBootstrapState> bootstrap() =>
      loadAppBootstrap(secureStore: storage);

  Future<void> expectPreserved() async {
    expect(
      await storage.readPlain(kPendingAccountMnemonicStorageKey),
      _journal,
    );
    expect(await storage.readPlain(_verifierKey), 'password-verifier');
    expect(await storage.readPlain(_verifierSaltKey), 'password-salt');
    expect(await storage.readPlain(kGiftWalletSetupStartedStorageKey), 'true');
  }

  Future<void> expectCleared(AppBootstrapState result) async {
    expect(result.hasBlockingFailure, isFalse);
    expect(result.initialLocation, '/welcome');
    expect(result.hasWallet, isFalse);
    expect(result.isPasswordConfigured, isFalse);
    expect(result.isUnlocked, isFalse);
    expect(await storage.readPlain(kPendingAccountMnemonicStorageKey), isNull);
    expect(await storage.readPlain(_verifierKey), isNull);
    expect(await storage.readPlain(_verifierSaltKey), isNull);
    expect(await storage.readPlain(kGiftWalletSetupStartedStorageKey), isNull);
    expect(await storage.readPlain(kThemeModeKey), 'dark');
  }

  for (final unlocked in [false, true]) {
    test(
      'bootstrap uses selected address and cache only when unlocked=$unlocked',
      () async {
        await database.writeAsString('wallet fixture');
        await storage.delete(kPendingAccountMnemonicStorageKey);
        await storage.delete(kGiftWalletSetupStartedStorageKey);
        await storage.writeString('zcash_active_account', 'second');
        rust.accounts = [
          for (final uuid in ['first', 'second'])
            rust_wallet.AccountInfo(
              uuid: uuid,
              name: uuid,
              birthdayHeight: 3000000,
              zip32AccountIndex: 0,
              isHardware: false,
              isSeedAnchor: uuid == 'first',
            ),
        ];
        if (unlocked) storage.setSessionPassword('passcode');
        final result = await bootstrap();
        expect(result.hasBlockingFailure, isFalse);
        expect(result.initialLocation, unlocked ? '/home' : '/unlock');
        expect(result.initialAccountState.accounts.length, 2);
        expect(rust.addressAccounts, unlocked ? ['second'] : isEmpty);
        expect(rust.cacheAccounts, unlocked ? ['second'] : isEmpty);
        expect(result.initialSyncSnapshot.hasAccountScopedData, isFalse);
        if (unlocked) {
          expect(result.initialAccountState.activeAddress, 'u1second');
          expect(
            result.initialSyncSnapshot.cachedBalance!.balance.ironwood,
            BigInt.from(100),
          );
        } else {
          expect(result.initialSyncSnapshot.cachedBalance, isNull);
        }
      },
    );
  }

  group('iOS reinstall bootstrap', () {
    const local = AccountInfo(uuid: 'local', name: 'Local', order: 0);
    const linked = AccountInfo(
      uuid: 'linked',
      name: 'Imported from Desktop',
      order: 1,
      walletLinkSourceAccountUuid: 'desktop',
    );

    Future<void> saveRetained(List<AccountInfo> accounts) async {
      await storage.writePlain(
        kWalletAccountsKey,
        jsonEncode(accounts.map((account) => account.toJson()).toList()),
      );
      for (final account in accounts) {
        await storage.writePlain(
          'zcash_account_mnemonic_${account.uuid}',
          '{"v":1,"n":"AA==","c":"AA==","m":"AA=="}',
        );
      }
    }

    Future<AppBootstrapState> iosBootstrap() =>
        loadAppBootstrap(secureStore: storage, detectIosKeychainRecovery: true);

    test(
      'retained ciphertext opens the previous-wallet screen and preserves setup data',
      () async {
        await saveRetained([local]);
        final result = await iosBootstrap();
        expect(result.initialLocation, kIosPreviousWalletPath);
        expect(result.hasWallet, isFalse);
        expect(result.isUnlocked, isFalse);
        expect(result.iosKeychainRecoveryPending, isTrue);
        await expectPreserved();
        expect(rust.listCalls, 0);
      },
    );

    test(
      'a legacy Wallet Link account cannot silently become index zero',
      () async {
        await saveRetained([local, linked]);
        final result = await iosBootstrap();
        expect(result.initialLocation, kIosPreviousWalletPath);
        expect(result.iosKeychainRecoveryPending, isTrue);
        final candidates = await iosKeychainRecoveryAccounts(storage, [
          local,
          linked,
        ]);
        expect(candidates.map((candidate) => candidate.account.uuid), [
          'local',
        ]);
        expect(candidates.single.zip32AccountIndex, 0);
        await expectPreserved();
        expect(await storage.hasEncryptedAccountMnemonic(linked.uuid), isTrue);
      },
    );

    test('an existing DB backfills the index and still opens Unlock', () async {
      await saveRetained([linked]);
      await database.writeAsString('existing iOS database');
      rust.accounts = [
        const rust_wallet.AccountInfo(
          uuid: 'linked',
          name: 'Linked',
          birthdayHeight: 2000000,
          zip32AccountIndex: 7,
          isHardware: false,
          isSeedAnchor: false,
        ),
      ];
      final result = await iosBootstrap();
      expect(result.initialLocation, '/unlock');
      expect(result.iosKeychainRecoveryPending, isFalse);
      final saved =
          jsonDecode((await storage.readPlain(kWalletAccountsKey))!) as List;
      expect(saved.single['zip32AccountIndex'], 7);

      await database.delete();
      await iosWalletInstallMarker(support).delete();
      final reinstalled = await iosBootstrap();
      expect(reinstalled.initialLocation, kIosPreviousWalletPath);
      expect(reinstalled.iosKeychainRecoveryPending, isTrue);
    });

    test(
      'restart publishes a completed staging DB before listing accounts',
      () async {
        await saveRetained([local]);
        final stage = IosKeychainRecoveryJournal.staging(storage);
        final recovered = local.copyWith(uuid: 'new', zip32AccountIndex: 0);
        await File(stage.dbPath(support)).writeAsString('staged iOS wallet');
        await stage
            .ready([recovered], recovered.uuid, sourceUuids: [local.uuid])
            .write(storage);
        rust.accounts = [
          const rust_wallet.AccountInfo(
            uuid: 'new',
            name: 'Local',
            birthdayHeight: 2000000,
            zip32AccountIndex: 0,
            isHardware: false,
            isSeedAnchor: true,
          ),
        ];

        final result = await iosBootstrap();
        expect(result.initialLocation, '/unlock');
        expect(result.initialAccountState.activeAccountUuid, 'new');
        expect(await storage.readPlain(kWalletDbNameKey), stage.dbName);
        expect(await IosKeychainRecoveryJournal.read(storage), isNull);
        expect(
          await storage.readPlain('$kRetainedIosSetupPrefix${stage.dbName}'),
          _journal,
        );
        expect(
          await storage.readPlain(kPendingAccountMnemonicStorageKey),
          isNull,
        );
        expect(await storage.hasEncryptedAccountMnemonic(local.uuid), isFalse);
      },
    );

    test('an unfinished staging DB stays inactive on restart', () async {
      await saveRetained([local]);
      final stage = IosKeychainRecoveryJournal.staging(storage);
      await File(stage.dbPath(support)).writeAsString('unfinished iOS wallet');
      await stage.write(storage);
      final result = await iosBootstrap();
      expect(result.initialLocation, kIosPreviousWalletPath);
      expect(result.iosKeychainRecoveryPending, isTrue);
      expect(await storage.readPlain(kWalletDbNameKey), _dbName);
      expect(rust.listCalls, 0);
      await expectPreserved();
    });

    test(
      'an interrupted setup on a known install keeps the normal retry',
      () async {
        await iosWalletInstallMarker(support).create();
        await expectCleared(await iosBootstrap());
      },
    );

    test(
      'credentials without accounts leave ordinary onboarding available',
      () async {
        await storage.delete(kPendingAccountMnemonicStorageKey);
        await storage.delete(kGiftWalletSetupStartedStorageKey);
        final result = await iosBootstrap();
        expect(result.initialLocation, '/welcome');
        expect(result.hasWallet, isFalse);
        expect(result.isPasswordConfigured, isFalse);
        expect(result.iosKeychainRecoveryPending, isFalse);
        expect(await storage.readPlain(_verifierKey), isNull);
        expect(await storage.readPlain(kThemeModeKey), 'dark');
      },
    );

    test(
      'an interrupted ordinary setup clears only the unfinished credential',
      () async {
        await iosWalletInstallMarker(support).create();
        await storage.delete(kPendingAccountMnemonicStorageKey);
        await storage.delete(kGiftWalletSetupStartedStorageKey);

        await expectCleared(await iosBootstrap());
        expect(await storage.readPlain(kWalletDbNameKey), _dbName);
        expect(await storage.pendingIosWalletReset(), isNull);
      },
    );

    test(
      'an unlisted mnemonic keeps its credentials on the same install',
      () async {
        await saveRetained([linked]);
        await iosWalletInstallMarker(support).create();
        await storage.delete(kWalletAccountsKey);
        await storage.delete(kPendingAccountMnemonicStorageKey);
        await storage.delete(kGiftWalletSetupStartedStorageKey);

        expect((await iosBootstrap()).hasBlockingFailure, isTrue);
        expect(await storage.readPlain(_verifierKey), 'password-verifier');
        expect(await storage.readPlain(_verifierSaltKey), 'password-salt');
        expect(await storage.hasEncryptedAccountMnemonic(linked.uuid), isTrue);
        expect(await storage.pendingIosWalletReset(), isNull);
      },
    );

    test(
      'a legacy linked wallet is cleared before ordinary onboarding',
      () async {
        await saveRetained([linked]);
        final oldNetwork = kZcashDefaultNetworkName == ZcashNetwork.testnet.name
            ? ZcashNetwork.mainnet.name
            : ZcashNetwork.testnet.name;
        await storage.writeString(kWalletNetworkKey, oldNetwork);
        await storage.writeString(
          kRpcEndpointUrlKey,
          'https://previous.example:443',
        );
        await storage.writeString(
          kRpcEndpointPresetKey,
          kCustomRpcEndpointPresetId,
        );
        await storage.writePlain(
          'zcash_secure_store_salt',
          'original encryption salt',
        );
        await storage.writePlain(kAppLanguageKey, 'ko');

        final result = await iosBootstrap();

        await expectCleared(result);
        expect(result.iosKeychainRecoveryPending, isFalse);
        expect(result.network, kZcashDefaultNetworkName);
        expect(
          result.rpcEndpointConfig.lightwalletdUrl,
          defaultRpcEndpointConfig(result.network).lightwalletdUrl,
        );
        expect(await backend.readAll(), {
          kThemeModeKey: 'dark',
          kAppLanguageKey: 'ko',
        });
        expect(await iosWalletInstallMarker(support).exists(), isTrue);
        expect(rust.listCalls, 0);

        final reopened = await iosBootstrap();
        await expectCleared(reopened);
        expect(reopened.network, result.network);
        expect(
          reopened.rpcEndpointConfig.lightwalletdUrl,
          result.rpcEndpointConfig.lightwalletdUrl,
        );
        expect(await storage.readPlain(kWalletDbNameKey), isNot(_dbName));
      },
    );

    test(
      'does not delete keys when the reset journal cannot be saved',
      () async {
        await saveRetained([linked]);
        backend.failNextWriteFor = _iosWalletResetPendingKey;

        expect((await iosBootstrap()).hasBlockingFailure, isTrue);
        await expectPreserved();
        expect(await storage.hasEncryptedAccountMnemonic(linked.uuid), isTrue);
        expect(await storage.pendingIosWalletReset(), isNull);
        await expectCleared(await iosBootstrap());
      },
    );

    test('an interrupted reset completes before first-wallet setup', () async {
      await saveRetained([linked]);
      backend.failNextDeleteFor = _verifierSaltKey;
      expect((await iosBootstrap()).hasBlockingFailure, isTrue);
      expect(await storage.pendingIosWalletReset(), (
        dbName: _dbName,
        startFresh: false,
      ));
      expect(await storage.readPlain(_verifierSaltKey), 'password-salt');

      await expectCleared(await iosBootstrap());
      expect(await storage.pendingIosWalletReset(), isNull);
      expect(await storage.readPlain(kWalletAccountsKey), isNull);
      expect(await storage.hasEncryptedAccountMnemonic(linked.uuid), isFalse);
      expect(rust.listCalls, 0);
    });

    test(
      'a reset resumes after deleting all wallet items and the DB name',
      () async {
        await saveRetained([linked]);
        backend.failNextDeleteFor = _iosWalletResetPendingKey;
        expect((await iosBootstrap()).hasBlockingFailure, isTrue);
        expect(await backend.readAll(), {
          kThemeModeKey: 'dark',
          _iosWalletResetPendingKey: _dbName,
        });

        await expectCleared(await iosBootstrap());
        expect(await storage.pendingIosWalletReset(), isNull);
        expect(await storage.readPlain(kWalletDbNameKey), isNot(_dbName));
      },
    );

    for (final key in [_verifierSaltKey, _iosWalletResetPendingKey]) {
      test(
        'an interrupted confirmed discard preserves language (delete $key)',
        () async {
          await saveRetained([local]);
          expect(
            (await iosBootstrap()).initialLocation,
            kIosPreviousWalletPath,
          );
          await iosWalletInstallMarker(support).create();
          await storage.writePlain(kAppLanguageKey, 'ko');
          await storage.writePlain(
            kRpcEndpointPresetKey,
            kCustomRpcEndpointPresetId,
          );
          await storage.writePlain(
            kRpcEndpointUrlKey,
            'https://previous.example:443',
          );
          backend.failNextDeleteFor = key;
          var cleanupCalls = 0;
          await expectLater(
            storage.resetRetainedIosWallet(
              _dbName,
              clearNetworkPrivacy: () async => cleanupCalls++,
            ),
            throwsStateError,
          );
          expect(cleanupCalls, key == _verifierSaltKey ? 0 : 1);
          expect(await storage.pendingIosWalletReset(), (
            dbName: _dbName,
            startFresh: true,
          ));
          expect(await storage.readPlain(kAppLanguageKey), 'ko');
          final preferences = await SharedPreferences.getInstance();
          await preferences.setBool(kTorEnabledPreferenceKey, true);

          final orphan = await File(
            '${support.path}/zcash_wallet_orphan.db',
          ).create();
          await database.create();
          expect((await iosBootstrap()).hasBlockingFailure, isTrue);
          expect(await storage.pendingIosWalletReset(), (
            dbName: _dbName,
            startFresh: true,
          ));
          expect(rust.networkRouteRequests, isEmpty);
          await database.delete();

          final restarted = await iosBootstrap();
          expect(restarted.initialLocation, '/welcome');
          expect(restarted.appLanguage, AppLanguage.ko);
          expect(
            restarted.rpcEndpointConfig.lightwalletdUrl,
            defaultRpcEndpointConfig(restarted.network).lightwalletdUrl,
          );
          expect(restarted.isPasswordConfigured, isFalse);
          expect(
            await storage.hasEncryptedAccountMnemonic(local.uuid),
            isFalse,
          );
          expect(preferences.getBool(kTorEnabledPreferenceKey), isNull);
          expect(rust.networkRouteRequests, [false]);
          expect(await storage.pendingIosWalletReset(), isNull);
          expect(await orphan.exists(), isTrue);
        },
      );
    }

    test(
      'a restored DB stops an interrupted reset before deleting more keys',
      () async {
        await saveRetained([linked]);
        backend.failNextDeleteFor = _verifierSaltKey;
        expect((await iosBootstrap()).hasBlockingFailure, isTrue);
        await database.writeAsString('restored database');
        final items = await backend.readAll();

        expect((await iosBootstrap()).hasBlockingFailure, isTrue);
        expect(await backend.readAll(), items);
      },
    );

    test(
      'a missing DB pointer cannot authorize a reset when a wallet file exists',
      () async {
        await saveRetained([linked]);
        await storage.delete(kWalletDbNameKey);
        await File(
          '${support.path}/zcash_wallet_000000000000000000000000.db',
        ).create();

        expect((await iosBootstrap()).hasBlockingFailure, isTrue);
        await expectPreserved();
        expect(await storage.hasEncryptedAccountMnemonic(linked.uuid), isTrue);
        expect(await storage.pendingIosWalletReset(), isNull);
      },
    );

    test(
      'wallet records with an install marker cannot authorize a reset',
      () async {
        await saveRetained([linked]);
        await iosWalletInstallMarker(support).create();

        expect((await iosBootstrap()).hasBlockingFailure, isTrue);
        await expectPreserved();
        expect(await storage.hasEncryptedAccountMnemonic(linked.uuid), isTrue);
      },
    );

    test('a Keychain read failure cannot authorize a reset', () async {
      await saveRetained([linked.copyWith(zip32AccountIndex: 7)]);
      backend.failNextReadFor = 'zcash_account_mnemonic_linked';

      expect((await iosBootstrap()).hasBlockingFailure, isTrue);
      await expectPreserved();
      expect(await storage.hasEncryptedAccountMnemonic(linked.uuid), isTrue);
    });

    test('an unrecognized mnemonic format cannot authorize a reset', () async {
      await saveRetained([linked.copyWith(zip32AccountIndex: 7)]);
      const secretKey = 'zcash_account_mnemonic_linked';
      const unknownFormat = '{"v":2}';
      await storage.writePlain(secretKey, unknownFormat);

      expect((await iosBootstrap()).hasBlockingFailure, isTrue);
      await expectPreserved();
      expect(await storage.readPlain(secretKey), unknownFormat);
      expect(await storage.pendingIosWalletReset(), isNull);
    });

    test('an unresolved password rotation cannot authorize a reset', () async {
      await saveRetained([linked]);
      const rotationKey = 'zcash_rotation_in_progress';
      const failedRotation = '{"v":1,"kind":"rollbackFailed"}';
      await storage.writePlain(rotationKey, failedRotation);

      expect((await iosBootstrap()).hasBlockingFailure, isTrue);
      await expectPreserved();
      expect(await storage.readPlain(rotationKey), failedRotation);
      expect(await storage.hasEncryptedAccountMnemonic(linked.uuid), isTrue);
      expect(await storage.pendingIosWalletReset(), isNull);
    });

    test('an unreadable existing iOS path is not a reinstall', () async {
      await saveRetained([local]);
      await database.writeAsString('unreadable iOS wallet');
      rust.reportMissingDb = true;
      final result = await iosBootstrap();
      expect(result.hasBlockingFailure, isTrue);
      await expectPreserved();
    });
  });

  test('restart before DB creation clears only the incomplete setup', () async {
    await expectCleared(await bootstrap());
    expect(rust.listCalls, 0);
    // The next launch stays eligible for normal passcode setup.
    await expectCleared(await bootstrap());
  });

  test('a successfully inspected empty DB also allows cleanup', () async {
    await database.writeAsString('empty wallet DB');
    await expectCleared(await bootstrap());
    expect(rust.listCalls, 1);
    expect(await database.readAsString(), 'empty wallet DB');
  });

  test('a created DB account keeps the journal and routes to unlock', () async {
    await database.writeAsString('created wallet DB');
    rust.accounts = [
      rust_wallet.AccountInfo(
        uuid: 'created-account',
        name: 'Gift account',
        birthdayHeight: 3000000,
        zip32AccountIndex: 0,
        isHardware: false,
        isSeedAnchor: true,
      ),
    ];

    final result = await bootstrap();
    expect(result.hasBlockingFailure, isFalse);
    expect(result.initialLocation, '/unlock');
    expect(result.initialAccountState.activeAccountUuid, 'created-account');
    expect(result.initialAccountState.activeAddress, isNull);
    expect(result.isPasswordConfigured, isTrue);
    await expectPreserved();
  });

  test('saved account metadata prevents cleanup even without a DB', () async {
    await storage.writeString(
      'zcash_accounts',
      jsonEncode([
        const AccountInfo(
          uuid: 'saved-account',
          name: 'Saved',
          order: 0,
        ).toJson(),
      ]),
    );
    final result = await bootstrap();
    expect(result.initialLocation, '/unlock');
    await expectPreserved();
  });

  test(
    'DB inspection failure blocks startup without removing secrets',
    () async {
      await database.writeAsString('unreadable wallet DB');
      rust.listError = StateError('database read failed');
      final result = await bootstrap();
      expect(result.hasBlockingFailure, isTrue);
      expect(result.initialLocation, '/storage-unavailable');
      await expectPreserved();
    },
  );

  test('a false existence check cannot discard a present DB', () async {
    await database.writeAsString('wallet DB');
    rust.reportMissingDb = true;
    final result = await bootstrap();
    expect(result.hasBlockingFailure, isTrue);
    await expectPreserved();
    expect(await database.readAsString(), 'wallet DB');
  });

  test('malformed saved accounts are not proof of an empty wallet', () async {
    await storage.writeString('zcash_accounts', 'invalid account JSON');
    expect((await bootstrap()).hasBlockingFailure, isTrue);
    await expectPreserved();
  });

  test('credentials without Gift setup records are left unchanged', () async {
    await storage.delete(kPendingAccountMnemonicStorageKey);
    await storage.delete(kGiftWalletSetupStartedStorageKey);
    final result = await bootstrap();
    expect(result.initialLocation, '/welcome');
    expect(result.isPasswordConfigured, isTrue);
    expect(await storage.readPlain(_verifierKey), 'password-verifier');
    expect(await storage.readPlain(_verifierSaltKey), 'password-salt');
  });

  Future<void> seedImportHandoff() async {
    await storage.delete(kPendingAccountMnemonicStorageKey);
    await storage.delete(kGiftWalletSetupStartedStorageKey);
    await storage.writePlain(kGiftClaimImportHandoffStorageKey, _journal);
  }

  for (final emptyDatabaseExists in [false, true]) {
    test(
      'import interrupted before account creation resets passcode with DB=$emptyDatabaseExists',
      () async {
        await seedImportHandoff();
        if (emptyDatabaseExists) {
          await database.writeAsString('empty wallet DB');
        }

        await expectCleared(await bootstrap());
        // The unclaimed bearer still belongs to import recovery. Repeated
        // launches remain eligible to set a passcode before storing a mnemonic.
        expect(
          await storage.readPlain(kGiftClaimImportHandoffStorageKey),
          _journal,
        );
        await expectCleared(await bootstrap());
      },
    );
  }

  test('import handoff preserves credentials for a durable account', () async {
    await seedImportHandoff();
    await database.writeAsString('imported wallet DB');
    rust.accounts = [
      rust_wallet.AccountInfo(
        uuid: 'imported-account',
        name: 'Imported',
        birthdayHeight: 3000000,
        zip32AccountIndex: 0,
        isHardware: false,
        isSeedAnchor: true,
      ),
    ];
    final result = await bootstrap();
    expect(result.initialLocation, '/unlock');
    expect(result.isPasswordConfigured, isTrue);
    expect(await storage.readPlain(_verifierKey), 'password-verifier');
    expect(
      await storage.readPlain(kGiftClaimImportHandoffStorageKey),
      _journal,
    );
  });

  test(
    'import DB inspection failure preserves credentials and blocks startup',
    () async {
      await seedImportHandoff();
      await database.writeAsString('unreadable imported wallet DB');
      rust.listError = StateError('database read failed');
      expect((await bootstrap()).hasBlockingFailure, isTrue);
      expect(await storage.readPlain(_verifierKey), 'password-verifier');
      expect(
        await storage.readPlain(kGiftClaimImportHandoffStorageKey),
        _journal,
      );
    },
  );

  test(
    'import handoff read failure preserves credentials and blocks startup',
    () async {
      await seedImportHandoff();
      backend.failNextReadFor = kGiftClaimImportHandoffStorageKey;
      expect((await bootstrap()).hasBlockingFailure, isTrue);
      expect(await storage.readPlain(_verifierKey), 'password-verifier');
      expect(
        await storage.readPlain(kGiftClaimImportHandoffStorageKey),
        _journal,
      );
    },
  );

  for (final key in [
    _verifierSaltKey,
    _verifierKey,
    kPendingAccountMnemonicStorageKey,
    kGiftWalletSetupStartedStorageKey,
  ]) {
    test(
      'cleanup interrupted at $key is repeated on the next launch',
      () async {
        backend.failNextDeleteFor = key;
        final interrupted = await bootstrap();
        expect(interrupted.hasBlockingFailure, isTrue);
        expect(
          await storage.readPlain(kGiftWalletSetupStartedStorageKey),
          'true',
        );
        expect(
          await storage.readPlain(_verifierSaltKey),
          key == _verifierSaltKey || key == kPendingAccountMnemonicStorageKey
              ? 'password-salt'
              : isNull,
        );
        await expectCleared(await bootstrap());
      },
    );
  }

  test('journal read failure blocks startup and preserves the setup', () async {
    backend.failNextReadFor = kPendingAccountMnemonicStorageKey;
    expect((await bootstrap()).hasBlockingFailure, isTrue);
    await expectPreserved();
  });

  for (final savedCredentialKeys in [
    <String>[],
    [_verifierSaltKey],
    [_verifierSaltKey, _verifierKey],
  ]) {
    test(
      'a start marker without a journal cleans interrupted password writes: $savedCredentialKeys',
      () async {
        await storage.delete(kPendingAccountMnemonicStorageKey);
        for (final key in [_verifierSaltKey, _verifierKey]) {
          if (!savedCredentialKeys.contains(key)) await storage.delete(key);
        }
        await expectCleared(await bootstrap());
        await expectCleared(await bootstrap());
      },
    );
  }

  test(
    'a start marker alone preserves credentials when DB inspection fails',
    () async {
      await storage.delete(kPendingAccountMnemonicStorageKey);
      await database.writeAsString('unreadable wallet DB');
      rust.listError = StateError('database read failed');
      final result = await bootstrap();
      expect(result.hasBlockingFailure, isTrue);
      expect(
        await storage.readPlain(kGiftWalletSetupStartedStorageKey),
        'true',
      );
      expect(await storage.readPlain(_verifierKey), 'password-verifier');
      expect(await storage.readPlain(_verifierSaltKey), 'password-salt');
      expect(await database.readAsString(), 'unreadable wallet DB');
    },
  );

  test(
    'a durable account with only the start marker keeps its credentials',
    () async {
      await storage.delete(kPendingAccountMnemonicStorageKey);
      await storage.writeString(
        'zcash_accounts',
        jsonEncode([
          const AccountInfo(
            uuid: 'saved-account',
            name: 'Saved',
            order: 0,
          ).toJson(),
        ]),
      );
      final result = await bootstrap();
      expect(result.initialLocation, '/unlock');
      expect(result.isPasswordConfigured, isTrue);
      expect(result.initialAccountState.activeAccountUuid, 'saved-account');
      expect(
        await storage.readPlain(kGiftWalletSetupStartedStorageKey),
        isNull,
      );
      expect(await storage.readPlain(_verifierKey), 'password-verifier');
      expect(await storage.readPlain(_verifierSaltKey), 'password-salt');
    },
  );

  test(
    'a start marker read failure preserves setup and blocks startup',
    () async {
      backend.failNextReadFor = kGiftWalletSetupStartedStorageKey;
      expect((await bootstrap()).hasBlockingFailure, isTrue);
      await expectPreserved();
    },
  );

  test(
    'failed completed-marker cleanup keeps the account usable and retries',
    () async {
      await storage.delete(kPendingAccountMnemonicStorageKey);
      await storage.writeString(
        'zcash_accounts',
        jsonEncode([
          const AccountInfo(
            uuid: 'saved-account',
            name: 'Saved',
            order: 0,
          ).toJson(),
        ]),
      );
      backend.failNextDeleteFor = kGiftWalletSetupStartedStorageKey;
      final result = await bootstrap();
      expect(result.hasBlockingFailure, isFalse);
      expect(result.initialLocation, '/unlock');
      expect(result.isPasswordConfigured, isTrue);
      expect(
        await storage.readPlain(kGiftWalletSetupStartedStorageKey),
        'true',
      );
      expect(await storage.readPlain(_verifierKey), 'password-verifier');
      expect(await storage.readPlain(_verifierSaltKey), 'password-salt');
      expect((await bootstrap()).initialLocation, '/unlock');
      expect(
        await storage.readPlain(kGiftWalletSetupStartedStorageKey),
        isNull,
      );
    },
  );
}

class _BootstrapRustApi implements RustLibApi {
  List<rust_wallet.AccountInfo> accounts = [];
  Object? listError;
  bool reportMissingDb = false;
  int listCalls = 0;
  final addressAccounts = <String>[];
  final cacheAccounts = <String>[];
  final networkRouteRequests = <bool>[];

  void reset() {
    accounts = [];
    listError = null;
    reportMissingDb = false;
    listCalls = 0;
    addressAccounts.clear();
    cacheAccounts.clear();
    networkRouteRequests.clear();
  }

  @override
  Future<NetworkPrivacyStatus> crateApiNetworkPrivacyConfigureNetworkPrivacy({
    required bool enabled,
    required String torDirectory,
  }) async {
    networkRouteRequests.add(enabled);
    return NetworkPrivacyStatus.direct;
  }

  @override
  bool crateApiWalletWalletExists({required String dbPath}) =>
      !reportMissingDb && File(dbPath).existsSync();

  @override
  Future<void> crateApiWalletEnsureWalletDbMigrated({
    required String dbPath,
    required String network,
  }) async {}

  @override
  Future<List<rust_wallet.AccountInfo>> crateApiWalletListAccounts({
    required String dbPath,
    required String network,
  }) async {
    listCalls++;
    if (listError case final error?) throw error;
    return accounts;
  }

  @override
  Future<String> crateApiWalletGetUnifiedAddress({
    required String dbPath,
    required String network,
    String? accountUuid,
  }) async {
    addressAccounts.add(accountUuid!);
    return 'u1$accountUuid';
  }

  @override
  Future<String?> crateApiBalanceCacheLoadBalanceCache({
    required String dbPath,
    required String network,
    required String accountUuid,
  }) async {
    cacheAccounts.add(accountUuid);
    return CachedWalletBalance(
      rust_sync.WalletBalance(
        availability: rust_sync.WalletBalanceAvailability.available,
        transparentAuthority: rust_sync.TransparentBalanceAuthority.current,
        transparentPrivate: false,
        transparent: BigInt.zero,
        sapling: BigInt.zero,
        orchard: BigInt.zero,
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
        locked: BigInt.zero,
        ironwood: BigInt.from(100),
        spendable: BigInt.from(100),
        total: BigInt.from(100),
      ),
      DateTime.utc(2026),
    ).encode();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FailingStorage extends FlutterSecureStorage {
  String? failNextDeleteFor;
  String? failNextReadFor;
  String? failNextWriteFor;

  @override
  Future<void> write({
    required String key,
    required String? value,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) {
    if (key == failNextWriteFor) {
      failNextWriteFor = null;
      throw StateError('interrupted reset journal write');
    }
    return super.write(
      key: key,
      value: value,
      iOptions: iOptions,
      aOptions: aOptions,
      lOptions: lOptions,
      webOptions: webOptions,
      mOptions: mOptions,
      wOptions: wOptions,
    );
  }

  @override
  Future<void> delete({
    required String key,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) {
    if (key == failNextDeleteFor) {
      failNextDeleteFor = null;
      throw StateError('interrupted credential cleanup');
    }
    return super.delete(
      key: key,
      iOptions: iOptions,
      aOptions: aOptions,
      lOptions: lOptions,
      webOptions: webOptions,
      mOptions: mOptions,
      wOptions: wOptions,
    );
  }

  @override
  Future<String?> read({
    required String key,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) {
    if (key == failNextReadFor) {
      failNextReadFor = null;
      throw StateError('secure storage read failed');
    }
    return super.read(
      key: key,
      iOptions: iOptions,
      aOptions: aOptions,
      lOptions: lOptions,
      webOptions: webOptions,
      mOptions: mOptions,
      wOptions: wOptions,
    );
  }
}
