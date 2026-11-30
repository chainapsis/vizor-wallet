import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart' show ThemeMode;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zcash_wallet/src/app_bootstrap.dart';
import 'package:zcash_wallet/src/core/config/rpc_endpoint_config.dart';
import 'package:zcash_wallet/src/core/security/password_policy.dart';
import 'package:zcash_wallet/src/core/security/software_wallet_secret.dart';
import 'package:zcash_wallet/src/core/storage/app_secure_store.dart';
import 'package:zcash_wallet/src/core/storage/ios_keychain_wallet_recovery.dart';
import 'package:zcash_wallet/src/providers/account_provider.dart';
import 'package:zcash_wallet/src/providers/app_security_provider.dart';
import 'package:zcash_wallet/src/providers/biometric_unlock_provider.dart';
import 'package:zcash_wallet/src/rust/api/wallet.dart' as rust_wallet;
import 'package:zcash_wallet/src/rust/frb_generated.dart';

const _oldPasscode = '12345678';
const _differentPasscode = '23456789';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final rust = _RecoveryRust();
  setUpAll(() => RustLib.initMock(api: rust));
  tearDownAll(RustLib.dispose);

  const linked = AccountInfo(
    uuid: 'old-linked',
    name: 'Linked',
    order: 0,
    zip32AccountIndex: 7,
    profilePictureId: 'pfp-04',
    walletLinkSourceAccountUuid: 'desktop-account',
    setupPending: true,
  );
  const local = AccountInfo(
    uuid: 'old-local',
    name: 'Local',
    order: 1,
    isSeedAnchor: true,
  );

  late Directory directory;
  late _RecoveryStore store;
  late ProviderContainer container;
  late AccountNotifier accounts;
  var databaseChanged = 0;

  setUp(() async {
    rust.imports.clear();
    rust.stagedAccounts.clear();
    rust.failLinked = false;
    databaseChanged = 0;
    directory = await Directory.systemTemp.createTemp('vizor-ios-recovery-');
    const paths = MethodChannel('plugins.flutter.io/path_provider');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(paths, (_) async => directory.path);
    addTearDown(() async {
      messenger.setMockMethodCallHandler(paths, null);
      await directory.delete(recursive: true);
    });
    FlutterSecureStorage.setMockInitialValues({
      kWalletDbNameKey: 'previous.db',
      kWalletNetworkKey: 'main',
      kWalletAccountsKey: jsonEncode([linked.toJson(), local.toJson()]),
      kWalletActiveAccountKey: linked.uuid,
    });
    store = _RecoveryStore({
      linked.uuid: const SoftwareWalletSecret(
        mnemonic: 'linked mnemonic',
        bip39Passphrase: 'preserved passphrase',
      ),
      local.uuid: const SoftwareWalletSecret(mnemonic: 'local mnemonic'),
    });
    container = ProviderContainer(
      overrides: [
        appBootstrapProvider.overrideWithValue(
          AppBootstrapState(
            initialLocation: '/welcome',
            initialAccountState: const AccountState(),
            initialSyncSnapshot: AppSyncSnapshot.empty,
            network: 'main',
            rpcEndpointConfig: defaultRpcEndpointConfig('main'),
            themeMode: ThemeMode.system,
            privacyModeEnabled: false,
            isPasswordConfigured: true,
            isUnlocked: false,
            passwordRotationRecoveryFailed: false,
            iosKeychainRecoveryPending: true,
          ),
        ),
        accountProvider.overrideWith(
          () => AccountNotifier.testing(store: store),
        ),
        appSecurityProvider.overrideWith(
          () => AppSecurityNotifier.testing(store: store),
        ),
        biometricUnlockProvider.overrideWith(_Biometrics.new),
      ],
    );
    addTearDown(container.dispose);
    await container.read(accountProvider.future);
    accounts = container.read(accountProvider.notifier);
  });

  Future<bool> recover({
    String passcode = _oldPasscode,
    String newPasscode = _differentPasscode,
    bool Function()? current,
  }) => accounts.recoverIosKeychainWallet(
    passcode: passcode,
    newPasscode: newPasscode,
    birthdayHeight: 2400000,
    isCurrentRequest: current ?? () => true,
    onDatabaseChanged: () => databaseChanged++,
  );

  test(
    'restores exact indices, metadata, active account, and encrypted keys',
    () async {
      expect(await recover(), isTrue);
      expect(rust.imports, [
        (index: 0, first: true, height: BigInt.from(2400000), passphrase: ''),
        (
          index: 7,
          first: false,
          height: BigInt.from(2400000),
          passphrase: 'preserved passphrase',
        ),
      ]);
      final wallet = container.read(accountProvider).requireValue;
      expect(wallet.accounts.map((account) => account.uuid), [
        'new-7',
        'new-0',
      ]);
      expect(wallet.accounts.first.name, linked.name);
      expect(wallet.accounts.first.profilePictureId, linked.profilePictureId);
      expect(wallet.accounts.first.setupPending, isTrue);
      expect(
        wallet.accounts.first.walletLinkSourceAccountUuid,
        'desktop-account',
      );
      expect(wallet.activeAccountUuid, 'new-7');
      expect(wallet.activeAddress, 'u-new-7');
      expect(await store.readPlain(kWalletDbNameKey), isNot('previous.db'));
      expect(store.secrets.keys, unorderedEquals(['new-0', 'new-7']));
      expect(store.secrets['new-7']?.bip39Passphrase, 'preserved passphrase');
      expect(container.read(appSecurityProvider).isUnlocked, isTrue);
      expect(
        container.read(appSecurityProvider).iosRecoveryBiometricsPending,
        isTrue,
      );
      expect(
        store.requireSessionPasswordForNativeSecretUse(),
        _differentPasscode,
      );
      expect(
        await store.readPlain(kIosRecoveryBiometricsDbNameKey),
        await store.readPlain(kWalletDbNameKey),
      );
      expect(databaseChanged, 1);
    },
  );

  test(
    'partial DB failure keeps the old wallet intact and can retry',
    () async {
      rust.failLinked = true;
      await expectLater(recover(), throwsStateError);
      expect(container.read(accountProvider).requireValue.hasAccounts, isFalse);
      expect(await store.readPlain(kWalletDbNameKey), 'previous.db');
      expect(store.secrets.keys, containsAll([local.uuid, linked.uuid]));
      expect(store.hasSessionPassword, isFalse);
      expect(databaseChanged, 0);
      final stage = await IosKeychainRecoveryJournal.read(store);
      expect(stage?.accounts, isNull);

      rust.failLinked = false;
      expect(await recover(), isTrue);
      expect(await store.readPlain(kWalletDbNameKey), stage?.dbName);
      expect(await IosKeychainRecoveryJournal.read(store), isNull);
    },
  );

  test(
    'wrong passcode and expired request leave the original state untouched',
    () async {
      await expectLater(
        recover(current: () => false),
        throwsA(isA<SecureStorageSessionChangedException>()),
      );
      expect(store.verifications, 0);
      const wrongPasscode = '11111111';
      expect(
        await recover(passcode: wrongPasscode, newPasscode: wrongPasscode),
        isFalse,
      );
      expect(rust.imports, isEmpty);
      expect(await IosKeychainRecoveryJournal.read(store), isNull);
      expect(store.hasSessionPassword, isFalse);
    },
  );

  test(
    'recovery rejects an invalid passcode before staging a wallet',
    () async {
      await expectLater(
        recover(newPasscode: ''),
        throwsA(isA<PasswordPolicyViolation>()),
      );
      expect(store.verifications, 0);
      expect(rust.imports, isEmpty);
      expect(await IosKeychainRecoveryJournal.read(store), isNull);
    },
  );

  test(
    'reusing the verified passcode completes recovery and offers biometrics',
    () async {
      expect(await recover(newPasscode: _oldPasscode), isTrue);
      expect(store.verifications, 1);
      expect(store.appliedPassword, _oldPasscode);
      expect(store.requireSessionPasswordForNativeSecretUse(), _oldPasscode);
      expect(container.read(accountProvider).requireValue.hasAccounts, isTrue);
      final security = container.read(appSecurityProvider);
      expect(security.isUnlocked, isTrue);
      expect(security.iosRecoveryBiometricsPending, isTrue);
      expect(await IosKeychainRecoveryJournal.read(store), isNull);
      expect(databaseChanged, 1);
    },
  );

  test('locking after the commit keeps the recovered wallet locked', () async {
    final security = container.read(appSecurityProvider.notifier);
    store.onApplyRotation = security.lock;

    expect(await recover(), isTrue);
    expect(container.read(accountProvider).requireValue.hasAccounts, isTrue);
    expect(container.read(appSecurityProvider).isUnlocked, isFalse);
    expect(
      container.read(appSecurityProvider).iosRecoveryBiometricsPending,
      isTrue,
    );
    expect(store.hasSessionPassword, isFalse);
  });
}

class _RecoveryStore extends AppSecureStore {
  _RecoveryStore(this.secrets)
    : super.testing(storage: const FlutterSecureStorage());

  final Map<String, SoftwareWalletSecret> secrets;
  var verifications = 0;
  String? _preparedPassword;
  String? appliedPassword;
  void Function()? onApplyRotation;

  @override
  Future<String> prepareIosRecoveryPasswordRotation({
    required String newPassword,
    required int generation,
    required Iterable<String> recoveredAccountUuids,
  }) async {
    _preparedPassword = newPassword;
    return 'prepared rotation';
  }

  @override
  Future<void> applyIosRecoveryPasswordRotation(String record) async {
    expect(record, 'prepared rotation');
    expect(_preparedPassword, isNotNull);
    appliedPassword = _preparedPassword;
    onApplyRotation?.call();
  }

  @override
  Future<bool> verifyPassword(String password) async {
    verifications++;
    clearSessionPassword();
    if (password != _oldPasscode) return false;
    setSessionPassword(password);
    return true;
  }

  @override
  Future<bool> hasEncryptedAccountMnemonic(String accountUuid) async =>
      secrets.containsKey(accountUuid);

  @override
  Future<SoftwareWalletSecret?> readAccountSoftwareWalletSecret(
    String accountUuid, {
    bool requireUnlockedSession = false,
  }) async => hasSessionPassword ? secrets[accountUuid] : null;

  @override
  Future<void> writeAccountMnemonic(
    String accountUuid,
    String mnemonic, {
    String bip39Passphrase = '',
  }) async {
    secrets[accountUuid] = SoftwareWalletSecret(
      mnemonic: mnemonic,
      bip39Passphrase: bip39Passphrase,
    );
  }

  @override
  Future<void> deleteAccountMnemonic(String accountUuid) async {
    secrets.remove(accountUuid);
  }
}

class _Biometrics extends BiometricUnlockNotifier {
  @override
  Future<BiometricUnlockState> build() async => BiometricUnlockState.initial;

  @override
  Future<void> disable() async {}
}

class _RecoveryRust implements RustLibApi {
  final imports =
      <({int index, bool first, BigInt? height, String passphrase})>[];
  final stagedAccounts = <rust_wallet.AccountInfo>[];
  var failLinked = false;

  @override
  bool crateApiWalletWalletExists({required String dbPath}) =>
      File(dbPath).existsSync();

  @override
  Future<List<rust_wallet.AccountInfo>> crateApiWalletListAccounts({
    required String dbPath,
    required String network,
  }) async => stagedAccounts.toList();

  @override
  Future<void> crateApiWalletEvictWalletSummaryCache({
    required String dbPath,
  }) async {
    stagedAccounts.clear();
  }

  @override
  Future<String> crateApiWalletGetUnifiedAddress({
    required String dbPath,
    required String network,
    String? accountUuid,
  }) async => 'u-$accountUuid';

  @override
  Future<rust_wallet.SoftwareWalletImportAccount>
  crateApiWalletImportSoftwareAccountAtIndex({
    required String mnemonic,
    required String bip39Passphrase,
    BigInt? birthdayHeight,
    required String network,
    required String dbPath,
    required String name,
    required int zip32AccountIndex,
    required bool isFirstWalletAccount,
  }) async {
    imports.add((
      index: zip32AccountIndex,
      first: isFirstWalletAccount,
      height: birthdayHeight,
      passphrase: bip39Passphrase,
    ));
    if (failLinked && zip32AccountIndex == 7) {
      throw StateError('simulated interrupted import');
    }
    await File(dbPath).writeAsString('staging DB');
    final uuid = 'new-$zip32AccountIndex';
    stagedAccounts.add(
      rust_wallet.AccountInfo(
        uuid: uuid,
        name: name,
        birthdayHeight: birthdayHeight!.toInt(),
        zip32AccountIndex: zip32AccountIndex,
        isHardware: false,
        isSeedAnchor: isFirstWalletAccount,
      ),
    );
    return rust_wallet.SoftwareWalletImportAccount(
      accountUuid: uuid,
      unifiedAddress: 'u-$uuid',
      zip32AccountIndex: zip32AccountIndex,
      name: name,
      isSeedAnchor: isFirstWalletAccount,
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
