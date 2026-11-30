import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zcash_wallet/src/core/config/network_config.dart';
import 'package:zcash_wallet/src/core/security/password_policy.dart';
import 'package:zcash_wallet/src/core/security/software_wallet_secret.dart';
import 'package:zcash_wallet/src/core/storage/app_secure_store.dart';
import 'package:zcash_wallet/src/core/storage/ios_keychain_wallet_recovery.dart';
import 'package:zcash_wallet/src/providers/account_models.dart';
import 'package:zcash_wallet/src/providers/voting/voting_service_providers.dart';
import 'package:zcash_wallet/src/rust/frb_generated.dart';
import '../../support/test_l10n.dart';

const _oldPassword = 'Oldpass1!';
const _newPassword = 'Newpass1!';
const _wrongPassword = 'Wrongpass1!';
const _accountUuid = 'test-account';
const _mnemonicKey = 'zcash_account_mnemonic_test-account';
const _externalEncryptedKey = 'external_encrypted_key';
const _mnemonic = 'abandon abandon abandon abandon abandon abandon';

const _passwordVerifierKey = 'zcash_password_verifier';
const _passwordVerifierSaltKey = 'zcash_password_verifier_salt';
const _rotationInProgressKey = 'zcash_rotation_in_progress';
const _migrationCompleteKey = 'zcash_mnemonic_storage_migrated_v1';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late AppSecureStore store;
  TargetPlatform? previousTargetPlatform;

  setUpAll(() {
    RustLib.initMock(api: _RustSecretApiFake());
  });

  tearDownAll(RustLib.dispose);

  setUp(() async {
    previousTargetPlatform = debugDefaultTargetPlatformOverride;
    FlutterSecureStorage.setMockInitialValues({});
    store = AppSecureStore.testing(storage: const FlutterSecureStorage());
    await store.deleteAll();
  });

  tearDown(() async {
    await store.deleteAll();
    debugDefaultTargetPlatformOverride = previousTargetPlatform;
  });

  test('iOS secure-store migration waits for the native migrator', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    const channel = MethodChannel('test/keychain_accessibility_migration');
    MethodCall? received;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          received = call;
          return <String, Object?>{'status': 'complete', 'migrated': 1};
        });
    addTearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null);
    });

    await ensureIosSecureStoreAccessibilityMigrated(channel: channel);

    expect(received?.method, 'ensureFirstUnlockThisDeviceOnly');
    expect(received?.arguments, <String, Object?>{
      'service': secureStoreServiceForNetwork(kZcashDefaultNetworkName),
    });
  });

  test('iOS native migration errors fail closed as unavailable storage', () {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    const channel = MethodChannel('test/keychain_accessibility_failure');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (_) async {
          throw PlatformException(code: 'migration_conflict');
        });
    addTearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null);
    });

    expect(
      ensureIosSecureStoreAccessibilityMigrated(channel: channel),
      throwsA(isA<SecureStorageUnavailableException>()),
    );
  });

  test('changePassword rotates mnemonic payloads and verifier', () async {
    await store.configurePassword(_oldPassword);
    await store.writeAccountMnemonic(_accountUuid, _mnemonic);

    final didChange = await store.changePassword(
      currentPassword: _oldPassword,
      newPassword: _newPassword,
    );

    expect(didChange, isTrue);

    store.clearSessionPassword();
    expect(await store.verifyPasswordOnly(_oldPassword), isFalse);
    expect(await store.verifyPassword(_newPassword), isTrue);
    expect(await store.readAccountMnemonic(_accountUuid), _mnemonic);
  });

  test(
    'iOS recovery keeps the old password until its journal is committed',
    () async {
      await store.configurePassword(_oldPassword);
      await store.writePlain(kWalletDbNameKey, 'previous.db');
      await store.writeAccountMnemonic(_accountUuid, _mnemonic);
      final stage = IosKeychainRecoveryJournal.staging(store);
      await stage.write(store);
      await store.prepareIosRecoveryPasswordRotation(
        newPassword: _newPassword,
        generation: store.authenticationGeneration,
        recoveredAccountUuids: [_accountUuid],
      );

      store.clearSessionPassword();
      await (await IosKeychainRecoveryJournal.read(store))!.publish(store);
      expect(await store.readPlain(kWalletDbNameKey), 'previous.db');
      expect(await store.verifyPasswordOnly(_newPassword), isFalse);
      expect(await store.verifyPassword(_oldPassword), isTrue);
      expect(await store.readAccountMnemonic(_accountUuid), _mnemonic);
      expect(await store.readPlain(kIosRecoveryBiometricsDbNameKey), isNull);
    },
  );

  for (final reusePasscode in [false, true]) {
    test(
      'a committed iOS recovery replays an interrupted save while locked (reuse: $reusePasscode)',
      () async {
        final backend = _FailingWriteStorage(failKey: kWalletDbNameKey);
        final recoveryStore = AppSecureStore.testing(storage: backend);
        final confirmedPassword = reusePasscode ? _oldPassword : _newPassword;
        await recoveryStore.configurePassword(_oldPassword);
        final originalVerifierSalt = await recoveryStore.readPlain(
          _passwordVerifierSaltKey,
        );
        await recoveryStore.writePlain(kWalletDbNameKey, 'previous.db');
        await recoveryStore.writeAccountMnemonic(_accountUuid, _mnemonic);
        const excludedKey = 'zcash_account_mnemonic_excluded';
        const excludedPayload = '{"v":1,"n":"AA==","c":"AA==","m":"AA=="}';
        await recoveryStore.writePlain(excludedKey, excludedPayload);
        final stage = IosKeychainRecoveryJournal.staging(recoveryStore);
        final ready = stage.ready(
          const [AccountInfo(uuid: _accountUuid, name: 'Wallet', order: 0)],
          _accountUuid,
          sourceUuids: const [],
          passwordRotation: await recoveryStore
              .prepareIosRecoveryPasswordRotation(
                newPassword: confirmedPassword,
                generation: recoveryStore.authenticationGeneration,
                recoveredAccountUuids: [_accountUuid],
              ),
        );
        await ready.write(recoveryStore);
        backend.failNextMatchingWrite = true;
        await expectLater(ready.publish(recoveryStore), throwsStateError);

        final restarted = AppSecureStore.testing(storage: backend);
        final journal = (await IosKeychainRecoveryJournal.read(restarted))!;
        await journal.publish(restarted);
        expect(restarted.hasSessionPassword, isFalse);
        expect(await restarted.readPlain(kWalletDbNameKey), journal.dbName);
        expect(
          await restarted.readPlain(kIosRecoveryBiometricsDbNameKey),
          journal.dbName,
        );
        expect(await IosKeychainRecoveryJournal.read(restarted), isNull);
        expect(
          await restarted.readPlain(_passwordVerifierSaltKey),
          isNot(originalVerifierSalt),
        );
        expect(await restarted.verifyPasswordOnly(_oldPassword), reusePasscode);
        expect(await restarted.verifyPassword(confirmedPassword), isTrue);
        expect(await restarted.readAccountMnemonic(_accountUuid), _mnemonic);
        expect(await restarted.readPlain(excludedKey), excludedPayload);
      },
    );
  }

  test('payment-link secrets stay encrypted across password rotation', () async {
    const recoveryPayload =
        '{"link":"https://example.test/payment-links/open#v1=secret-mnemonic-payload"}';
    const receivedPayload =
        '{"claimLink":"https://example.test/payment-links/open#v1=received-secret-payload"}';
    const pendingPayload = '{"mnemonic":"pending-gift-secret"}';
    await store.configurePassword(_oldPassword);
    await store.writeSecretString(
      kPendingAccountMnemonicStorageKey,
      pendingPayload,
    );
    expect(
      await store.readPlain(kPendingAccountMnemonicStorageKey),
      isNot(contains('pending-gift-secret')),
    );
    await store.writeSecretString(
      kPaymentLinkRecoveryStorageKey,
      recoveryPayload,
    );
    await store.writeSecretString(
      kPaymentLinkReceivedStorageKey,
      receivedPayload,
    );

    final storedBeforeRotation = await store.readPlain(
      kPaymentLinkRecoveryStorageKey,
    );
    expect(storedBeforeRotation, isNot(contains('secret-mnemonic-payload')));
    final receivedBeforeRotation = await store.readPlain(
      kPaymentLinkReceivedStorageKey,
    );
    expect(receivedBeforeRotation, isNot(contains('received-secret-payload')));

    final didChange = await store.changePassword(
      currentPassword: _oldPassword,
      newPassword: _newPassword,
    );

    expect(didChange, isTrue);
    store.clearSessionPassword();
    expect(await store.verifyPassword(_newPassword), isTrue);
    expect(
      await store.readSecretStringWithOptions(
        kPaymentLinkRecoveryStorageKey,
        requireUnlockedSession: true,
      ),
      recoveryPayload,
    );
    expect(
      await store.readSecretStringWithOptions(
        kPaymentLinkReceivedStorageKey,
        requireUnlockedSession: true,
      ),
      receivedPayload,
    );
    expect(
      await store.readSecretStringWithOptions(
        kPendingAccountMnemonicStorageKey,
        requireUnlockedSession: true,
      ),
      pendingPayload,
    );
  });

  test('readAccountMnemonicBytes returns mutable mnemonic bytes', () async {
    await store.configurePassword(_oldPassword);
    await store.writeAccountMnemonic(_accountUuid, _mnemonic);

    final bytes = await store.readAccountMnemonicBytes(_accountUuid);

    expect(bytes, isNotNull);
    expect(utf8.decode(bytes!), _mnemonic);
    bytes.fillRange(0, bytes.length, 0);
    expect(bytes.every((byte) => byte == 0), isTrue);
    expect(await store.readAccountMnemonic(_accountUuid), _mnemonic);
  });

  test('stores and reads BIP39 passphrase-backed recovery material', () async {
    const passphrase = '  My TREZOR phrase  ';
    await store.configurePassword(_oldPassword);
    await store.writeAccountMnemonic(
      _accountUuid,
      _mnemonic,
      bip39Passphrase: passphrase,
    );

    final secret = await store.readAccountSoftwareWalletSecret(_accountUuid);
    final nativeBytes = await store.readAccountMnemonicBytes(_accountUuid);

    expect(await store.readAccountMnemonic(_accountUuid), _mnemonic);
    expect(secret?.mnemonic, _mnemonic);
    expect(secret?.bip39Passphrase, passphrase);
    expect(utf8.decode(nativeBytes!), contains('"bip39Passphrase"'));
    expect(utf8.decode(nativeBytes), contains(passphrase));
  });

  test('rejects a malformed software wallet secret from storage', () async {
    await store.configurePassword(_oldPassword);
    await store.writeSecretString(_mnemonicKey, '{"version":1');

    await expectLater(
      store.readAccountMnemonic(_accountUuid),
      throwsA(isA<SoftwareWalletSecretFormatException>()),
    );
    await expectLater(
      store.readAccountSoftwareWalletSecret(_accountUuid),
      throwsA(isA<SoftwareWalletSecretFormatException>()),
    );
  });

  test('native secret use requires an unlocked session password', () async {
    expect(
      store.requireSessionPasswordForNativeSecretUse,
      throwsA(isA<StateError>()),
    );

    await store.configurePassword(_oldPassword);

    expect(store.requireSessionPasswordForNativeSecretUse(), _oldPassword);

    store.clearSessionPassword();
    expect(
      store.requireSessionPasswordForNativeSecretUse,
      throwsA(isA<StateError>()),
    );
  });

  test(
    'Ironwood migration pending tx salt is account and network scoped',
    () async {
      final first = await store.getOrCreateIronwoodMigrationPendingTxSaltBase64(
        network: 'test',
        accountUuid: 'account-1',
      );
      final second = await store
          .getOrCreateIronwoodMigrationPendingTxSaltBase64(
            network: 'test',
            accountUuid: 'account-1',
          );
      final otherAccount = await store
          .getOrCreateIronwoodMigrationPendingTxSaltBase64(
            network: 'test',
            accountUuid: 'account-2',
          );
      final otherNetwork = await store
          .getOrCreateIronwoodMigrationPendingTxSaltBase64(
            network: 'main',
            accountUuid: 'account-1',
          );

      expect(second, first);
      expect(base64Decode(first), hasLength(16));
      expect(otherAccount, isNot(first));
      expect(otherNetwork, isNot(first));
      expect(
        await store.readPlain(
          AppSecureStore.ironwoodMigrationPendingTxSaltKey(
            network: 'test',
            accountUuid: 'account-1',
          ),
        ),
        first,
      );
    },
  );

  test(
    'voting hotkey round-trips, requires unlock, and deletes idempotently',
    () async {
      await store.configurePassword(_oldPassword);
      final hotkey = List<int>.generate(32, (index) => index);

      await store.votingHotkeys.getOrCreate(
        accountUuid: 'account-1',
        roundId: 'round-1',
        generate: () async => hotkey,
        allowCreation: true,
      );

      expect(
        await store.readVotingHotkey(
          accountUuid: 'account-1',
          roundId: 'round-1',
        ),
        hotkey,
      );

      store.clearSessionPassword();
      expect(
        await store.readVotingHotkey(
          accountUuid: 'account-1',
          roundId: 'round-1',
        ),
        isNull,
      );

      expect(await store.verifyPassword(_oldPassword), isTrue);
      await store.deleteVotingHotkey(
        accountUuid: 'account-1',
        roundId: 'round-1',
      );
      await store.deleteVotingHotkey(
        accountUuid: 'account-1',
        roundId: 'round-1',
      );
      expect(
        await store.readVotingHotkey(
          accountUuid: 'account-1',
          roundId: 'round-1',
        ),
        isNull,
      );
    },
  );

  test('hotkey creation survives provider container replacement', () async {
    // Default providers must share the actual application storage owner.
    final appStore = AppSecureStore.instance;
    await appStore.configurePassword(_oldPassword);
    addTearDown(appStore.clearSessionPassword);
    final generationStarted = Completer<void>();
    final generationGate = Completer<List<int>>();
    addTearDown(() {
      if (!generationGate.isCompleted) generationGate.complete([7]);
    });
    final firstContainer = ProviderContainer();
    final first = firstContainer
        .read(votingHotkeyStoreProvider)
        .getOrCreate(
          accountUuid: 'account-1',
          roundId: 'round-1',
          allowCreation: true,
          generate: () {
            generationStarted.complete();
            return generationGate.future;
          },
        );
    await generationStarted.future;
    firstContainer.dispose();

    final secondContainer = ProviderContainer();
    addTearDown(secondContainer.dispose);
    final second = secondContainer
        .read(votingHotkeyStoreProvider)
        .getOrCreate(
          accountUuid: 'account-1',
          roundId: 'round-1',
          allowCreation: true,
          generate: () async =>
              fail('replacement container generated another key'),
        );
    expect(identical(first, second), isTrue);
    generationGate.complete([7]);
    expect(await first, [7]);
    expect(await second, [7]);
    expect(
      await appStore.readVotingHotkey(
        accountUuid: 'account-1',
        roundId: 'round-1',
      ),
      [7],
    );
  });

  test('deleteVotingHotkeysForAccount only clears matching account', () async {
    await store.configurePassword(_oldPassword);
    await store.votingHotkeys.getOrCreate(
      accountUuid: 'account-1',
      roundId: 'round-1',
      generate: () async => const [1],
      allowCreation: true,
    );
    await store.votingHotkeys.getOrCreate(
      accountUuid: 'account-2',
      roundId: 'round-1',
      generate: () async => const [2],
      allowCreation: true,
    );

    await store.deleteVotingHotkeysForAccount('account-1');

    expect(
      await store.readVotingHotkey(
        accountUuid: 'account-1',
        roundId: 'round-1',
      ),
      isNull,
    );
    expect(
      await store.readVotingHotkey(
        accountUuid: 'account-2',
        roundId: 'round-1',
      ),
      const [2],
    );
  });

  test('platform storage failures surface as storage unavailable', () async {
    store = AppSecureStore.testing(storage: _PlatformFailingReadStorage());

    await expectLater(
      () => store.readString('zcash_accounts'),
      throwsA(
        isA<SecureStorageUnavailableException>()
            .having(
              (error) => error.operation,
              'operation',
              'read "zcash_accounts"',
            )
            .having((error) => error.cause, 'cause', isA<PlatformException>()),
      ),
    );
  });

  test('direct storage exceptions surface as storage unavailable', () async {
    store = AppSecureStore.testing(storage: _DirectFailingReadStorage());

    await expectLater(
      () => store.readString('zcash_accounts'),
      throwsA(
        isA<SecureStorageUnavailableException>()
            .having(
              (error) => error.operation,
              'operation',
              'read "zcash_accounts"',
            )
            .having((error) => error.cause, 'cause', isA<FormatException>()),
      ),
    );
  });

  test('changePassword journal stores only roll-forward data', () async {
    final blockingStorage = _BlockingDeleteStorage(
      blockKey: _rotationInProgressKey,
    );
    store = AppSecureStore.testing(storage: blockingStorage);
    await store.configurePassword(_oldPassword);
    await store.writeAccountMnemonic(_accountUuid, _mnemonic);
    final originalPayload = await store.readPlain(_mnemonicKey);
    final oldVerifier = await store.readPlain(_passwordVerifierKey);

    blockingStorage.blockNextDelete = true;
    final rotation = store.changePassword(
      currentPassword: _oldPassword,
      newPassword: _newPassword,
    );
    await blockingStorage.deleteStarted.future;

    final journal = await store.readPlain(_rotationInProgressKey);
    expect(journal, isNotNull);
    expect(journal, contains('"v":1'));
    expect(journal, contains('rotatedValue'));
    expect(journal, isNot(contains('originalValue')));
    expect(journal, isNot(contains('oldVerifier')));
    expect(journal, isNot(contains(originalPayload!)));
    expect(journal, isNot(contains(oldVerifier!)));

    blockingStorage.release();
    expect(await rotation, isTrue);
    expect(await store.readPlain(_rotationInProgressKey), isNull);
  });

  test(
    'changePassword keeps old cleanup policy with forward-only journal',
    () async {
      final failingStorage = _FailingDeleteStorage(
        failKey: _rotationInProgressKey,
      );
      store = AppSecureStore.testing(storage: failingStorage);
      await store.configurePassword(_oldPassword);
      await store.writeSecretString(_mnemonicKey, _mnemonic);
      final originalPayload = await store.readPlain(_mnemonicKey);
      final oldVerifier = await store.readPlain(_passwordVerifierKey);

      failingStorage.failNextMatchingDelete = true;

      final didChange = await store.changePassword(
        currentPassword: _oldPassword,
        newPassword: _newPassword,
      );

      expect(didChange, isTrue);

      final retainedJournal = await store.readPlain(_rotationInProgressKey);
      expect(retainedJournal, isNotNull);
      expect(retainedJournal, contains('rotatedValue'));
      expect(retainedJournal, isNot(contains('originalValue')));
      expect(retainedJournal, isNot(contains('oldVerifier')));
      expect(retainedJournal, isNot(contains(originalPayload!)));
      expect(retainedJournal, isNot(contains(oldVerifier!)));

      store.clearSessionPassword();
      expect(await store.verifyPasswordOnly(_oldPassword), isFalse);
      expect(await store.verifyPassword(_newPassword), isTrue);
      expect(await store.readAccountMnemonic(_accountUuid), _mnemonic);
    },
  );

  test(
    'changePassword rejects wrong current password without rotating',
    () async {
      await store.configurePassword(_oldPassword);
      await store.writeSecretString(_mnemonicKey, _mnemonic);
      final originalPayload = await store.readPlain(_mnemonicKey);

      final didChange = await store.changePassword(
        currentPassword: _wrongPassword,
        newPassword: _newPassword,
      );

      expect(didChange, isFalse);
      expect(await store.readPlain(_rotationInProgressKey), isNull);
      expect(await store.readPlain(_mnemonicKey), originalPayload);
      expect(await store.verifyPassword(_oldPassword), isTrue);
      expect(await store.readAccountMnemonic(_accountUuid), _mnemonic);
    },
  );

  test('changePassword rejects invalid or unchanged new passwords', () async {
    await store.configurePassword(_oldPassword);

    expect(
      () =>
          store.changePassword(currentPassword: _oldPassword, newPassword: ''),
      throwsA(isA<ArgumentError>()),
    );
    expect(
      () => store.changePassword(
        currentPassword: _oldPassword,
        newPassword: _oldPassword,
      ),
      throwsA(isA<ArgumentError>()),
    );
    expect(
      validateRequiredWalletPassword(testL10n, ''),
      testL10n.passwordPolicyMinLength(kWalletPasswordMinLength),
    );
  });

  test('changePassword only rotates app-managed secret payloads', () async {
    await store.configurePassword(_oldPassword);
    await store.writeAccountMnemonic(_accountUuid, _mnemonic);
    await store.votingHotkeys.getOrCreate(
      accountUuid: 'account-1',
      roundId: 'round-1',
      generate: () async => const [1, 2, 3],
      allowCreation: true,
    );
    await store.writeSecretString(_externalEncryptedKey, 'external secret');
    final externalPayload = await store.readPlain(_externalEncryptedKey);

    final didChange = await store.changePassword(
      currentPassword: _oldPassword,
      newPassword: _newPassword,
    );

    expect(didChange, isTrue);
    expect(await store.readPlain(_externalEncryptedKey), externalPayload);
    expect(await store.readAccountMnemonic(_accountUuid), _mnemonic);
    expect(
      await store.readVotingHotkey(
        accountUuid: 'account-1',
        roundId: 'round-1',
      ),
      const [1, 2, 3],
    );
  });

  test('changePassword rejects unreadable mnemonic payloads', () async {
    await store.configurePassword(_oldPassword);
    await store.writeString(_mnemonicKey, 'not encrypted json');

    await expectLater(
      () => store.changePassword(
        currentPassword: _oldPassword,
        newPassword: _newPassword,
      ),
      throwsA(isA<StateError>()),
    );

    expect(await store.readPlain(_rotationInProgressKey), isNull);
    expect(await store.verifyPasswordOnly(_newPassword), isFalse);
    expect(await store.verifyPassword(_oldPassword), isTrue);
    expect(await store.readPlain(_mnemonicKey), 'not encrypted json');
  });

  test('changePassword rolls back if the verifier write fails', () async {
    final failingStorage = _FailingWriteStorage(failKey: _passwordVerifierKey);
    store = AppSecureStore.testing(storage: failingStorage);
    await store.configurePassword(_oldPassword);
    await store.writeAccountMnemonic(_accountUuid, _mnemonic);
    final originalPayload = await store.readPlain(_mnemonicKey);

    failingStorage.failNextMatchingWrite = true;

    await expectLater(
      () => store.changePassword(
        currentPassword: _oldPassword,
        newPassword: _newPassword,
      ),
      throwsA(
        isA<StateError>().having(
          (error) => error.message,
          'message',
          'forced write failure',
        ),
      ),
    );

    expect(await store.readPlain(_rotationInProgressKey), isNull);
    expect(await store.readPlain(_mnemonicKey), originalPayload);
    expect(await store.verifyPasswordOnly(_newPassword), isFalse);
    expect(await store.verifyPassword(_oldPassword), isTrue);
    expect(await store.readAccountMnemonic(_accountUuid), _mnemonic);
  });

  test(
    'recoverInterruptedPasswordRotation rolls forward from journal',
    () async {
      await store.configurePassword(_oldPassword);
      await store.writeSecretString(_mnemonicKey, _mnemonic);

      final oldVerifierSalt = await store.readPlain(_passwordVerifierSaltKey);
      final oldVerifier = await store.readPlain(_passwordVerifierKey);
      final originalPayload = await store.readPlain(_mnemonicKey);

      await store.changePassword(
        currentPassword: _oldPassword,
        newPassword: _newPassword,
      );
      final rotatedPayload = await store.readPlain(_mnemonicKey);
      final newVerifierSalt = await store.readPlain(_passwordVerifierSaltKey);
      final newVerifier = await store.readPlain(_passwordVerifierKey);

      await store.writePlain(_mnemonicKey, originalPayload!);
      await store.writePlain(_passwordVerifierSaltKey, oldVerifierSalt!);
      await store.writePlain(_passwordVerifierKey, oldVerifier!);
      await store.writePlain(
        _rotationInProgressKey,
        jsonEncode({
          'v': 1,
          'newVerifierSalt': newVerifierSalt,
          'newVerifier': newVerifier,
          'entries': [
            {'key': _mnemonicKey, 'rotatedValue': rotatedPayload},
          ],
        }),
      );
      store.clearSessionPassword();

      await store.recoverInterruptedPasswordRotation();

      expect(await store.readPlain(_rotationInProgressKey), isNull);
      expect(await store.verifyPasswordOnly(_oldPassword), isFalse);
      expect(await store.verifyPassword(_newPassword), isTrue);
      expect(await store.readAccountMnemonic(_accountUuid), _mnemonic);
    },
  );

  test('changePassword waits for concurrent mnemonic writes', () async {
    const lateAccountUuid = 'late-account';
    const lateMnemonicKey = 'zcash_account_mnemonic_late-account';
    const lateMnemonic = 'legal winner thank year wave sausage worth useful';
    final blockingStorage = _BlockingWriteStorage(blockKey: lateMnemonicKey);
    store = AppSecureStore.testing(storage: blockingStorage);
    await store.configurePassword(_oldPassword);
    await store.writeAccountMnemonic(_accountUuid, _mnemonic);

    blockingStorage.blockNextWrite = true;
    final lateWrite = store.writeAccountMnemonic(lateAccountUuid, lateMnemonic);
    await blockingStorage.writeStarted.future;

    final rotation = store.changePassword(
      currentPassword: _oldPassword,
      newPassword: _newPassword,
    );
    final rotationReachedSnapshot = await Future.any([
      blockingStorage.readAllFinished.future.then((_) => true),
      Future<void>.delayed(const Duration(seconds: 6)).then((_) => false),
    ]);

    if (rotationReachedSnapshot) {
      await rotation;
    }
    blockingStorage.release();
    await lateWrite;
    if (!rotationReachedSnapshot) {
      await rotation;
    }

    store.clearSessionPassword();
    expect(await store.verifyPassword(_newPassword), isTrue);
    expect(await store.readAccountMnemonic(lateAccountUuid), lateMnemonic);
  });

  test(
    'rollback sentinel write failure does not roll forward on recovery',
    () async {
      final failingStorage = _CountingFailingWriteStorage();
      store = AppSecureStore.testing(storage: failingStorage);
      await store.configurePassword(_oldPassword);
      await store.writeSecretString(_mnemonicKey, _mnemonic);
      failingStorage
        ..failWriteNumberFor(_passwordVerifierKey, 2)
        ..failWriteNumberFor(_passwordVerifierKey, 3);

      await expectLater(
        () => store.changePassword(
          currentPassword: _oldPassword,
          newPassword: _newPassword,
        ),
        throwsA(isA<StateError>()),
      );

      final recoveryRecord = await store.readPlain(_rotationInProgressKey);
      expect(recoveryRecord, contains('rollbackFailed'));
      await expectLater(
        () => store.recoverInterruptedPasswordRotation(),
        throwsA(isA<PasswordRotationRecoveryFailedException>()),
      );
      await expectLater(
        () => store.changePassword(
          currentPassword: _oldPassword,
          newPassword: _newPassword,
        ),
        throwsA(isA<PasswordRotationRecoveryFailedException>()),
      );
    },
  );

  test(
    'delete waits for password rotation before deleting mnemonics',
    () async {
      final blockingStorage = _BlockingWriteStorage(
        blockKey: _rotationInProgressKey,
      );
      store = AppSecureStore.testing(storage: blockingStorage);
      await store.configurePassword(_oldPassword);
      await store.writeAccountMnemonic(_accountUuid, _mnemonic);

      blockingStorage.blockNextWrite = true;
      final rotation = store.changePassword(
        currentPassword: _oldPassword,
        newPassword: _newPassword,
      );
      await blockingStorage.writeStarted.future;

      final delete = store.deleteAccountMnemonic(_accountUuid);
      blockingStorage.release();
      await rotation;
      await delete;

      store.clearSessionPassword();
      expect(await store.verifyPassword(_newPassword), isTrue);
      expect(await store.readAccountMnemonic(_accountUuid), isNull);
    },
  );

  test('account mnemonic writes use mnemonic storage only', () async {
    final regularStorage = _MapStorage('regular');
    final mnemonicStorage = _MapStorage('mnemonic');
    store = AppSecureStore.testing(
      storage: regularStorage,
      mnemonicStorage: mnemonicStorage,
    );

    await store.configurePassword(_oldPassword);
    await store.writeAccountMnemonic(_accountUuid, _mnemonic);

    expect(regularStorage.valueFor(_mnemonicKey), isNull);
    expect(mnemonicStorage.valueFor(_mnemonicKey), isNotNull);
    expect(await store.readAccountMnemonic(_accountUuid), _mnemonic);
  });

  group('Linux keyring value codec', () {
    const accountsJson =
        '[{"uuid":"550e8400-e29b-41d4-a716-446655440000","name":"Account 1"}]';

    /// Mirrors flutter_secure_storage_linux, which keeps every entry in one
    /// JSON object that a passwordless gnome-keyring cannot reload once it
    /// contains a backslash.
    Future<bool> keyringItemHasEscapes(_MapStorage storage) async =>
        jsonEncode(await storage.readAll()).contains(r'\');

    test('stores JSON values and secrets without JSON escapes', () async {
      final storage = _MapStorage('linux');
      store = AppSecureStore.testing(
        storage: storage,
        encodeLinuxKeyringValues: true,
      );

      await store.writePlain(kWalletDbNameKey, 'zcash_wallet_abc.db');
      await store.writeString('zcash_accounts', accountsJson);
      await store.configurePassword(_oldPassword);
      await store.writeAccountMnemonic(_accountUuid, _mnemonic);

      expect(await keyringItemHasEscapes(storage), isFalse);
      expect(storage.valueFor(kWalletDbNameKey), 'zcash_wallet_abc.db');
      expect(await store.readPlain(kWalletDbNameKey), 'zcash_wallet_abc.db');
      expect(await store.readString('zcash_accounts'), accountsJson);
      expect(await store.readAccountMnemonic(_accountUuid), _mnemonic);
    });

    test('re-encodes legacy values and keeps them readable', () async {
      final storage = _MapStorage('linux');
      await storage.write(key: 'zcash_accounts', value: accountsJson);
      await storage.write(key: kWalletDbNameKey, value: 'zcash_wallet_abc.db');
      store = AppSecureStore.testing(
        storage: storage,
        encodeLinuxKeyringValues: true,
      );
      expect(await store.readString('zcash_accounts'), accountsJson);

      await store.encodeLegacyLinuxKeyringValues();

      expect(await keyringItemHasEscapes(storage), isFalse);
      expect(storage.valueFor(kWalletDbNameKey), 'zcash_wallet_abc.db');
      expect(await store.readString('zcash_accounts'), accountsJson);
    });

    test('re-encoding survives a keyring reload between writes', () async {
      const encryptedSecret = '{"v":1,"c":"cGF5bG9hZA=="}';
      final storage = _PasswordlessKeyringStorage({
        kWalletDbNameKey: 'zcash_wallet_abc.db',
        'zcash_accounts': accountsJson,
        _mnemonicKey: encryptedSecret,
      });
      store = AppSecureStore.testing(
        storage: storage,
        encodeLinuxKeyringValues: true,
      );

      await store.encodeLegacyLinuxKeyringValues();

      expect(storage.reloadedEmpty, isTrue);
      expect(jsonEncode(await storage.readAll()), isNot(contains(r'\')));
      expect(await store.readPlain(kWalletDbNameKey), 'zcash_wallet_abc.db');
      expect(await store.readString('zcash_accounts'), accountsJson);
      expect(await store.readString(_mnemonicKey), encryptedSecret);
    });

    test('password rotation keeps encoded secrets readable', () async {
      final storage = _MapStorage('linux');
      store = AppSecureStore.testing(
        storage: storage,
        encodeLinuxKeyringValues: true,
      );
      await store.configurePassword(_oldPassword);
      await store.writeAccountMnemonic(_accountUuid, _mnemonic);

      final didChange = await store.changePassword(
        currentPassword: _oldPassword,
        newPassword: _newPassword,
      );

      expect(didChange, isTrue);
      expect(await keyringItemHasEscapes(storage), isFalse);
      store.clearSessionPassword();
      expect(await store.verifyPassword(_newPassword), isTrue);
      expect(await store.readAccountMnemonic(_accountUuid), _mnemonic);
    });

    test('other platforms store values unchanged', () async {
      final storage = _MapStorage('other');
      store = AppSecureStore.testing(
        storage: storage,
        encodeLinuxKeyringValues: false,
      );

      await store.writeString('zcash_accounts', accountsJson);
      await store.encodeLegacyLinuxKeyringValues();

      expect(storage.valueFor('zcash_accounts'), accountsJson);
    });
  });

  test('deleteAll clears separate mnemonic storage', () async {
    final operations = <String>[];
    final regularStorage = _MapStorage('regular', operations: operations);
    final mnemonicStorage = _MapStorage('mnemonic', operations: operations);
    store = AppSecureStore.testing(
      storage: regularStorage,
      mnemonicStorage: mnemonicStorage,
    );

    await store.configurePassword(_oldPassword);
    await store.writeString('regular_key', 'regular value');
    await store.writeAccountMnemonic(_accountUuid, _mnemonic);
    expect(regularStorage.valueFor('regular_key'), 'regular value');
    expect(mnemonicStorage.valueFor(_mnemonicKey), isNotNull);

    operations.clear();
    await store.deleteAll();

    expect(regularStorage.valueFor('regular_key'), isNull);
    expect(mnemonicStorage.valueFor(_mnemonicKey), isNull);
    expect(
      operations,
      containsAllInOrder(['regular.deleteAll', 'mnemonic.deleteAll']),
    );
    expect(store.hasSessionPassword, isFalse);
  });

  test(
    'locked mnemonic read skips keychain when session is required',
    () async {
      final operations = <String>[];
      final regularStorage = _MapStorage('regular', operations: operations);
      final mnemonicStorage = _MapStorage('mnemonic', operations: operations);
      store = AppSecureStore.testing(
        storage: regularStorage,
        mnemonicStorage: mnemonicStorage,
      );

      await store.configurePassword(_oldPassword);
      await store.writeAccountMnemonic(_accountUuid, _mnemonic);
      store.clearSessionPassword();
      operations.clear();

      expect(
        await store.readAccountMnemonic(
          _accountUuid,
          requireUnlockedSession: true,
        ),
        isNull,
      );
      expect(operations, isEmpty);
    },
  );

  test(
    'fresh macOS mnemonic survives lock unlock without legacy copy',
    () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      final operations = <String>[];
      final regularStorage = _MapStorage('regular', operations: operations);
      final mnemonicStorage = _MapStorage('mnemonic', operations: operations);
      store = AppSecureStore.testing(
        storage: regularStorage,
        mnemonicStorage: mnemonicStorage,
      );

      await store.configurePassword(_oldPassword);
      await store.writeAccountMnemonic(_accountUuid, _mnemonic);
      expect(regularStorage.valueFor(_mnemonicKey), isNull);
      expect(mnemonicStorage.valueFor(_mnemonicKey), isNotNull);

      store.clearSessionPassword();
      operations.clear();

      expect(await store.verifyPassword(_oldPassword), isTrue);
      expect(await store.readAccountMnemonic(_accountUuid), _mnemonic);
      expect(regularStorage.valueFor(_mnemonicKey), isNull);
      expect(mnemonicStorage.valueFor(_mnemonicKey), isNotNull);
      expect(regularStorage.valueFor(_migrationCompleteKey), 'true');
      expect(operations, contains('regular.readAll'));
      expect(operations, isNot(contains('mnemonic.write $_mnemonicKey')));
      expect(operations, isNot(contains('regular.delete $_mnemonicKey')));
    },
  );

  test(
    'macOS unlock migrates legacy mnemonic payloads write then delete',
    () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      final operations = <String>[];
      final regularStorage = _MapStorage('regular', operations: operations);
      final mnemonicStorage = _MapStorage('mnemonic', operations: operations);
      store = AppSecureStore.testing(
        storage: regularStorage,
        mnemonicStorage: mnemonicStorage,
      );

      await store.configurePassword(_oldPassword);
      await store.writeSecretString(_mnemonicKey, _mnemonic);
      store.clearSessionPassword();
      operations.clear();

      expect(await store.verifyPassword(_oldPassword), isTrue);

      expect(regularStorage.valueFor(_mnemonicKey), isNull);
      expect(mnemonicStorage.valueFor(_mnemonicKey), isNotNull);
      expect(await store.readAccountMnemonic(_accountUuid), _mnemonic);
      expect(
        operations,
        containsAllInOrder([
          'mnemonic.write $_mnemonicKey',
          'regular.delete $_mnemonicKey',
        ]),
      );
    },
  );

  test('macOS mnemonic migration flag skips repeated legacy scans', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    final operations = <String>[];
    final regularStorage = _MapStorage('regular', operations: operations);
    final mnemonicStorage = _MapStorage('mnemonic', operations: operations);
    store = AppSecureStore.testing(
      storage: regularStorage,
      mnemonicStorage: mnemonicStorage,
    );

    await store.configurePassword(_oldPassword);
    await store.writeSecretString(_mnemonicKey, _mnemonic);
    store.clearSessionPassword();

    expect(await store.verifyPassword(_oldPassword), isTrue);
    expect(regularStorage.valueFor(_migrationCompleteKey), 'true');
    expect(operations, contains('regular.readAll'));

    operations.clear();
    store.clearSessionPassword();

    expect(await store.verifyPassword(_oldPassword), isTrue);
    expect(operations, isNot(contains('regular.readAll')));
  });

  test('macOS unlock fails if mnemonic copy migration fails', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    final regularStorage = _MapStorage('regular');
    final mnemonicStorage = _FailingMapStorage('mnemonic');
    store = AppSecureStore.testing(
      storage: regularStorage,
      mnemonicStorage: mnemonicStorage,
    );

    await store.configurePassword(_oldPassword);
    await store.writeSecretString(_mnemonicKey, _mnemonic);
    store.clearSessionPassword();
    mnemonicStorage.failNextWriteFor(_mnemonicKey);

    expect(await store.verifyPassword(_oldPassword), isFalse);
    expect(store.hasSessionPassword, isFalse);
    expect(regularStorage.valueFor(_mnemonicKey), isNotNull);
    expect(mnemonicStorage.valueFor(_mnemonicKey), isNull);
    expect(regularStorage.valueFor(_migrationCompleteKey), isNull);
  });

  test(
    'macOS unlock allows legacy cleanup retry after delete failure',
    () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      final regularStorage = _FailingMapStorage('regular');
      final mnemonicStorage = _MapStorage('mnemonic');
      store = AppSecureStore.testing(
        storage: regularStorage,
        mnemonicStorage: mnemonicStorage,
      );

      await store.configurePassword(_oldPassword);
      await store.writeSecretString(_mnemonicKey, _mnemonic);
      store.clearSessionPassword();
      regularStorage.failNextDeleteFor(_mnemonicKey);

      expect(await store.verifyPassword(_oldPassword), isTrue);
      expect(await store.readAccountMnemonic(_accountUuid), _mnemonic);
      expect(regularStorage.valueFor(_mnemonicKey), isNotNull);
      expect(regularStorage.valueFor(_migrationCompleteKey), isNull);
    },
  );

  test(
    'macOS mnemonic reads do not fallback before unlock migration',
    () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      final regularStorage = _MapStorage('regular');
      final mnemonicStorage = _MapStorage('mnemonic');
      store = AppSecureStore.testing(
        storage: regularStorage,
        mnemonicStorage: mnemonicStorage,
      );

      await store.configurePassword(_oldPassword);
      await store.writeSecretString(_mnemonicKey, _mnemonic);

      expect(await store.readAccountMnemonic(_accountUuid), isNull);
    },
  );

  test('deleteAll waits for concurrent mnemonic writes', () async {
    const lateMnemonicKey = 'zcash_account_mnemonic_delete-all-account';
    const lateMnemonic = 'legal winner thank year wave sausage worth useful';
    final blockingStorage = _BlockingWriteStorage(blockKey: lateMnemonicKey);
    store = AppSecureStore.testing(storage: blockingStorage);
    await store.configurePassword(_oldPassword);

    blockingStorage.blockNextWrite = true;
    final lateWrite = store.writeSecretString(lateMnemonicKey, lateMnemonic);
    await blockingStorage.writeStarted.future;

    var deleteAllCompleted = false;
    final deleteAll = store.deleteAll().then((_) {
      deleteAllCompleted = true;
    });
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(deleteAllCompleted, isFalse);

    blockingStorage.release();
    await lateWrite;
    await deleteAll;

    expect(await store.readPlain(lateMnemonicKey), isNull);
    expect(store.hasSessionPassword, isFalse);
  });

  test(
    'clearPasswordConfiguration waits for concurrent mnemonic writes',
    () async {
      const lateMnemonicKey = 'zcash_account_mnemonic_clear-password-account';
      const lateMnemonic = 'legal winner thank year wave sausage worth useful';
      final blockingStorage = _BlockingWriteStorage(blockKey: lateMnemonicKey);
      store = AppSecureStore.testing(storage: blockingStorage);
      await store.configurePassword(_oldPassword);

      blockingStorage.blockNextWrite = true;
      final lateWrite = store.writeSecretString(lateMnemonicKey, lateMnemonic);
      await blockingStorage.writeStarted.future;

      var clearCompleted = false;
      final clear = store.clearPasswordConfiguration().then((_) {
        clearCompleted = true;
      });
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(clearCompleted, isFalse);

      blockingStorage.release();
      await lateWrite;
      await clear;

      expect(await store.readPlain(lateMnemonicKey), isNotNull);
      expect(store.hasSessionPassword, isFalse);
    },
  );
}

class _FailingWriteStorage extends FlutterSecureStorage {
  _FailingWriteStorage({required this.failKey});

  final String failKey;
  bool failNextMatchingWrite = false;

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
    if (failNextMatchingWrite && key == failKey) {
      failNextMatchingWrite = false;
      throw StateError('forced write failure');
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
}

class _PlatformFailingReadStorage extends FlutterSecureStorage {
  @override
  Future<String?> read({
    required String key,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async {
    throw PlatformException(
      code: 'Libsecret error',
      message: 'Failed to unlock the keyring',
    );
  }
}

class _DirectFailingReadStorage extends FlutterSecureStorage {
  @override
  Future<String?> read({
    required String key,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async {
    throw const FormatException('Encrypted storage is malformed.');
  }
}

class _MapStorage extends FlutterSecureStorage {
  _MapStorage(this.name, {List<String>? operations})
    : operations = operations ?? <String>[];

  final String name;
  final List<String> operations;
  final _values = <String, String>{};

  String? valueFor(String key) => _values[key];

  @override
  Future<String?> read({
    required String key,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async {
    operations.add('$name.read $key');
    return _values[key];
  }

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
  }) async {
    operations.add('$name.write $key');
    if (value == null) {
      _values.remove(key);
      return;
    }
    _values[key] = value;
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
  }) async {
    operations.add('$name.delete $key');
    _values.remove(key);
  }

  @override
  Future<Map<String, String>> readAll({
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async {
    operations.add('$name.readAll');
    return Map<String, String>.from(_values);
  }

  @override
  Future<void> deleteAll({
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async {
    operations.add('$name.deleteAll');
    _values.clear();
  }
}

class _FailingMapStorage extends _MapStorage {
  _FailingMapStorage(super.name);

  final _failNextWrite = <String>{};
  final _failNextDelete = <String>{};

  void failNextWriteFor(String key) {
    _failNextWrite.add(key);
  }

  void failNextDeleteFor(String key) {
    _failNextDelete.add(key);
  }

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
    if (_failNextWrite.remove(key)) {
      throw StateError('forced map write failure for $key');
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
    if (_failNextDelete.remove(key)) {
      throw StateError('forced map delete failure for $key');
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
}

class _BlockingWriteStorage extends FlutterSecureStorage {
  _BlockingWriteStorage({required this.blockKey});

  final String blockKey;
  var blockNextWrite = false;
  Completer<void> writeStarted = Completer<void>();
  Completer<void> readAllFinished = Completer<void>();
  final Completer<void> _release = Completer<void>();

  void release() {
    if (!_release.isCompleted) {
      _release.complete();
    }
  }

  @override
  Future<Map<String, String>> readAll({
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async {
    final values = await super.readAll(
      iOptions: iOptions,
      aOptions: aOptions,
      lOptions: lOptions,
      webOptions: webOptions,
      mOptions: mOptions,
      wOptions: wOptions,
    );
    if (!readAllFinished.isCompleted) {
      readAllFinished.complete();
    }
    return values;
  }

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
  }) async {
    if (blockNextWrite && key == blockKey) {
      blockNextWrite = false;
      if (!writeStarted.isCompleted) {
        writeStarted.complete();
      }
      await _release.future;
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
}

class _BlockingDeleteStorage extends FlutterSecureStorage {
  _BlockingDeleteStorage({required this.blockKey});

  final String blockKey;
  var blockNextDelete = false;
  Completer<void> deleteStarted = Completer<void>();
  final Completer<void> _release = Completer<void>();

  void release() {
    if (!_release.isCompleted) {
      _release.complete();
    }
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
  }) async {
    if (blockNextDelete && key == blockKey) {
      blockNextDelete = false;
      if (!deleteStarted.isCompleted) {
        deleteStarted.complete();
      }
      await _release.future;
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
}

class _FailingDeleteStorage extends FlutterSecureStorage {
  _FailingDeleteStorage({required this.failKey});

  final String failKey;
  bool failNextMatchingDelete = false;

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
    if (failNextMatchingDelete && key == failKey) {
      failNextMatchingDelete = false;
      throw StateError('forced delete failure');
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
}

class _CountingFailingWriteStorage extends FlutterSecureStorage {
  final _writeCounts = <String, int>{};
  final _failNext = <String>{};
  final _failWriteNumbers = <String, Set<int>>{};

  void failNextWriteFor(String key) {
    _failNext.add(key);
  }

  void failWriteNumberFor(String key, int writeNumber) {
    _failWriteNumbers.putIfAbsent(key, () => <int>{}).add(writeNumber);
  }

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
    final count = (_writeCounts[key] ?? 0) + 1;
    _writeCounts[key] = count;
    if (_failNext.remove(key) ||
        (_failWriteNumbers[key]?.remove(count) ?? false)) {
      throw StateError('forced write failure for $key');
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
}

class _RustSecretApiFake implements RustLibApi {
  @override
  Future<Uint8List> crateApiSecretDecryptSecretPayload({
    required String payloadJson,
    required String password,
    required String saltBase64,
  }) async {
    final payload = jsonDecode(payloadJson) as Map<String, dynamic>;
    final cipherText = payload['c'] as String;
    final mac = payload['m'] as String;
    if (mac != _fakeMac(password, saltBase64, cipherText)) {
      throw StateError('Failed to decrypt secure-storage payload');
    }
    return Uint8List.fromList(base64Decode(cipherText));
  }

  @override
  Future<String> crateApiSecretDeriveSecretPasswordVerifier({
    required String password,
    required String saltBase64,
  }) async {
    return base64Encode(utf8.encode('$saltBase64:$password'));
  }

  @override
  Future<String> crateApiSecretEncryptSecretPayload({
    required List<int> plainBytes,
    required String password,
    required String saltBase64,
  }) async {
    final cipherText = base64Encode(plainBytes);
    return jsonEncode({
      'v': 1,
      'n': base64Encode(utf8.encode('test-nonce')),
      'c': cipherText,
      'm': _fakeMac(password, saltBase64, cipherText),
    });
  }

  String _fakeMac(String password, String saltBase64, String cipherText) {
    return base64Encode(utf8.encode('$password:$saltBase64:$cipherText'));
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// Models flutter_secure_storage_linux on a passwordless gnome-keyring
/// collection. Every write rewrites one JSON item, and the first lookup after
/// a write reloads that item from the plaintext file, where an item containing
/// a backslash loads with an empty secret. It starts with the legacy item still
/// held in memory, as after two writes within the same second.
class _PasswordlessKeyringStorage extends FlutterSecureStorage {
  _PasswordlessKeyringStorage(Map<String, String> initial)
    : _item = Map.of(initial),
      _file = jsonEncode(initial);

  Map<String, String> _item;
  String _file;
  bool _fileChanged = false;
  bool reloadedEmpty = false;

  Map<String, String> _lookup() {
    if (_fileChanged) {
      _fileChanged = false;
      reloadedEmpty = reloadedEmpty || _file.contains(r'\');
      _item = _file.contains(r'\')
          ? {}
          : Map<String, String>.from(jsonDecode(_file) as Map);
    }
    return _item;
  }

  void _save(Map<String, String> item) {
    _item = item;
    _file = jsonEncode(item);
    _fileChanged = true;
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
  }) async => _lookup()[key];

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
  }) async {
    final item = Map.of(_lookup());
    if (value == null) {
      item.remove(key);
    } else {
      item[key] = value;
    }
    _save(item);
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
  }) async {
    final item = Map.of(_lookup());
    if (item.remove(key) != null) _save(item);
  }

  @override
  Future<Map<String, String>> readAll({
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async => Map.of(_lookup());

  @override
  Future<void> deleteAll({
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async => _save({});
}
