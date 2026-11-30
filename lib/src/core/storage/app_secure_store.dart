import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter/foundation.dart'
    show
        TargetPlatform,
        debugPrint,
        defaultTargetPlatform,
        kDebugMode,
        kIsWeb,
        visibleForTesting;
import 'package:flutter/services.dart' show MethodChannel, PlatformException;
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import '../config/network_config.dart';
import '../security/password_policy.dart';
import '../security/software_wallet_secret.dart';
import '../../rust/api/secret.dart' as rust_secret;
import 'voting_hotkey_store.dart';
import 'secure_storage_diagnostics.dart';
import 'linux_keyring_coordinator.dart';
import 'linux_keyring_value_codec.dart';

const kWalletDbNameKey = 'zcash_wallet_db_name';
const kWalletAccountsKey = 'zcash_accounts';
const kWalletActiveAccountKey = 'zcash_active_account';
const kWalletNetworkKey = 'zcash_wallet_network';
const kThemeModeKey = 'zcash_theme_mode';
const kAppLanguageKey = 'zcash_app_language';
const kPrivacyModeEnabledKey = 'zcash_privacy_mode_enabled';
// Written before a reveal; its presence forces hiding during crash recovery.
const kPrivacyModeRevealPendingKey = 'zcash_privacy_mode_reveal_pending_v1';
const kHideBalanceOnUnlockKey = 'zcash_hide_balance_on_unlock';
const kSyncKeepAwakeEnabledKey = 'zcash_sync_keep_awake_enabled';
const kSyncKeepAwakePromptSeenKey = 'zcash_sync_keep_awake_prompt_seen';

/// Flip to hide is off unless explicitly enabled in Settings.
const kFlipToHideBalanceEnabledKey = 'zcash_flip_to_hide_balance_enabled';
const kRpcEndpointUrlKey = 'zcash_rpc_endpoint_url';
const kRpcEndpointPresetKey = 'zcash_rpc_endpoint_preset';
const kPaymentLinkRecoveryStorageKey = 'zcash_gift_card_recovery_v1';
const kPaymentLinkReceivedStorageKey = 'zcash_gift_card_received_v1';

/// OS-protected bearer journal carried through first-wallet import.
const kGiftClaimImportHandoffStorageKey = 'zcash_gift_card_import_handoff_v1';

/// Encrypted creation journal written before a Gift wallet account exists.
const kPendingAccountMnemonicStorageKey = 'zcash_pending_account_mnemonic_v1';
const kRetainedIosSetupPrefix = 'zcash_ios_retained_setup_';
const _iosWalletResetPendingKey = 'zcash_ios_wallet_reset_pending_v1';
const _iosStartFreshResetPrefix = 'start-fresh:';

/// Locked-readable setup marker written before preparing a Gift wallet password.
/// Contains no recovery material or credentials.
const kGiftWalletSetupStartedStorageKey = 'zcash_gift_wallet_setup_started_v1';

/// Plain (locked-readable) count of Gift Card claims still in flight.
const kPaymentLinkClaimsInFlightCountKey =
    'zcash_gift_card_claims_in_flight_v1';
const kZcashExplorerUrlKey = 'zcash_explorer_url';
const _secureStoreSaltKey = 'zcash_secure_store_salt';
const _passwordVerifierKey = 'zcash_password_verifier';
const _passwordVerifierSaltKey = 'zcash_password_verifier_salt';
const _passwordRotationInProgressKey = 'zcash_rotation_in_progress';
const _passwordRotationRollbackFailedKind = 'rollbackFailed';
const _accountMnemonicKeyPrefix = 'zcash_account_mnemonic_';
const _ironwoodMigrationPendingTxSaltKeyPrefix =
    'zcash_ironwood_migration_pending_salt_';
const _accountMnemonicMigrationCompleteKey =
    'zcash_mnemonic_storage_migrated_v1';
const _votingHotkeyKeyPrefix = 'zcash_account_voting_hotkey_';
const _e2eUseFirstUnlockMnemonicKeychain = bool.fromEnvironment(
  'ZCASH_E2E_FIRST_UNLOCK_MNEMONIC_KEYCHAIN',
);
const _iosKeychainAccessibilityMigrationChannel = MethodChannel(
  'com.zcash.wallet/keychain_accessibility_migration',
);

Future<void> ensureIosSecureStoreAccessibilityMigrated({
  MethodChannel channel = _iosKeychainAccessibilityMigrationChannel,
}) async {
  if (kIsWeb || defaultTargetPlatform != TargetPlatform.iOS) return;
  final service = secureStoreServiceForNetwork(kZcashDefaultNetworkName);
  try {
    await channel.invokeMethod<Object?>(
      'ensureFirstUnlockThisDeviceOnly',
      <String, Object?>{'service': service},
    );
  } catch (error) {
    throw SecureStorageUnavailableException(
      operation: 'iOS Keychain accessibility migration',
      cause: error,
    );
  }
}

class PasswordRotationRecoveryFailedException implements Exception {
  const PasswordRotationRecoveryFailedException();

  @override
  String toString() =>
      'Password rotation rollback failed; automatic recovery is unsafe.'; // l10n-ignore: storage diagnostic label
}

class SecureStorageUnavailableException implements Exception {
  const SecureStorageUnavailableException({
    required this.operation,
    required this.cause,
  });

  final String operation;
  final Object cause;

  @override
  String toString() => 'Secure storage unavailable during $operation: $cause'; // l10n-ignore: storage diagnostic label
}

class SecureStorageSessionChangedException implements Exception {
  const SecureStorageSessionChangedException();

  @override
  String toString() => 'The wallet session changed. Try the operation again.'; // l10n-ignore: storage diagnostic label
}

class AppSecureStore {
  AppSecureStore._({
    FlutterSecureStorage? storage,
    FlutterSecureStorage? mnemonicStorage,
  }) : _storage = storage ?? _defaultStorage(),
       _mnemonicStorage = mnemonicStorage ?? _defaultMnemonicStorage(),
       _diagnostics = SecureStorageDiagnostics.instance,
       _keyringCoordinator = LinuxKeyringCoordinator.instance,
       enforcesSessionGeneration =
           !kIsWeb && defaultTargetPlatform == TargetPlatform.linux,
       encodesLinuxKeyringValues =
           !kIsWeb && defaultTargetPlatform == TargetPlatform.linux;

  @visibleForTesting
  AppSecureStore.testing({
    required FlutterSecureStorage storage,
    FlutterSecureStorage? mnemonicStorage,
    SecureStorageDiagnostics? diagnostics,
    LinuxKeyringCoordinator? keyringCoordinator,
    bool? enforceSessionGeneration,
    bool? encodeLinuxKeyringValues,
  }) : _storage = storage,
       _mnemonicStorage = mnemonicStorage ?? storage,
       _diagnostics = diagnostics ?? SecureStorageDiagnostics.instance,
       _keyringCoordinator = keyringCoordinator,
       enforcesSessionGeneration =
           enforceSessionGeneration ??
           (!kIsWeb && defaultTargetPlatform == TargetPlatform.linux),
       encodesLinuxKeyringValues =
           encodeLinuxKeyringValues ??
           (!kIsWeb && defaultTargetPlatform == TargetPlatform.linux);

  static final AppSecureStore instance = AppSecureStore._();

  static FlutterSecureStorage _defaultStorage() {
    final service = secureStoreServiceForNetwork(kZcashDefaultNetworkName);
    return FlutterSecureStorage(
      iOptions: IOSOptions(
        accountName: service,
        accessibility: KeychainAccessibility.first_unlock_this_device,
      ),
      aOptions: kZcashDefaultNetworkName == 'main'
          ? AndroidOptions.defaultOptions
          : AndroidOptions(sharedPreferencesName: service),
      mOptions: MacOsOptions(
        accountName: service,
        accessibility: KeychainAccessibility.first_unlock,
        usesDataProtectionKeychain: true,
      ),
    );
  }

  static FlutterSecureStorage _defaultMnemonicStorage() {
    final service = secureStoreServiceForNetwork(kZcashDefaultNetworkName);
    final macOsService = _mnemonicSecureStoreServiceForNetwork(
      kZcashDefaultNetworkName,
    );
    return FlutterSecureStorage(
      iOptions: IOSOptions(
        accountName: service,
        accessibility: KeychainAccessibility.first_unlock_this_device,
      ),
      aOptions: kZcashDefaultNetworkName == 'main'
          ? AndroidOptions.defaultOptions
          : AndroidOptions(sharedPreferencesName: service),
      mOptions: MacOsOptions(
        accountName: macOsService,
        accessibility: kDebugMode && _e2eUseFirstUnlockMnemonicKeychain
            ? KeychainAccessibility.first_unlock
            : KeychainAccessibility.unlocked,
        usesDataProtectionKeychain: true,
      ),
    );
  }

  final FlutterSecureStorage _storage;
  final FlutterSecureStorage _mnemonicStorage;
  final SecureStorageDiagnostics _diagnostics;
  final LinuxKeyringCoordinator? _keyringCoordinator;
  final _secretMutationLock = _AsyncLock();
  final bool enforcesSessionGeneration;

  /// Whether stored values pass through the Linux keyring codec. See
  /// `encodeLinuxKeyringValue` for the gnome-keyring failure it prevents.
  final bool encodesLinuxKeyringValues;
  int _sessionGeneration = 0;
  int _authenticationGeneration = 0;

  /// Shared across provider containers so creation outlives the initiating UI.
  late final votingHotkeys = VotingHotkeyStore(
    readHotkey: readVotingHotkey,
    writeHotkey: writeVotingHotkey,
    deleteHotkey: deleteVotingHotkey,
  );
  String? _sessionPassword;

  bool get hasSessionPassword => _sessionPassword != null;

  /// Authentication ownership is enforced on every platform. Keep this separate
  /// from Linux secret-consumer checks, which also select native signing paths.
  int get authenticationGeneration => _authenticationGeneration;

  bool isAuthenticationGenerationCurrent(int generation) =>
      generation == _authenticationGeneration;

  void _checkAuthenticationGeneration(int generation) {
    if (!isAuthenticationGenerationCurrent(generation)) {
      throw const SecureStorageSessionChangedException();
    }
  }

  /// Capture before awaiting credentials and check again before using them.
  /// Linux keyring requests can remain pending while the wallet session changes.
  int get sessionGeneration => _sessionGeneration;

  bool isSessionGenerationCurrent(int generation) =>
      !enforcesSessionGeneration || generation == _sessionGeneration;

  /// Account switching and deletion invalidate earlier secret consumers before
  /// their asynchronous work starts, while keeping the current wallet unlocked.
  void invalidatePendingSecretOperations() {
    if (enforcesSessionGeneration) {
      _sessionGeneration++;
      _authenticationGeneration++;
    }
  }

  void _checkSessionGeneration(int generation) {
    if (!isSessionGenerationCurrent(generation)) {
      throw const SecureStorageSessionChangedException();
    }
  }

  String requireSessionPasswordForNativeSecretUse() {
    final password = _sessionPassword;
    if (password == null) {
      throw StateError('Secret storage requires an unlocked session.');
    }
    return password;
  }

  Future<String> ensureWalletDbName() async {
    final existing = await readPlain(kWalletDbNameKey);
    if (existing != null && existing.isNotEmpty) {
      return existing;
    }

    final dbName = newWalletDbName();
    await writePlain(kWalletDbNameKey, dbName);
    return dbName;
  }

  String newWalletDbName() => 'zcash_wallet_${_randomHex(12)}.db';

  /// Re-stores Linux keyring values written before the value codec existed.
  ///
  /// Every write rewrites the plugin's whole JSON item, so one legacy value
  /// with a quote keeps the item unreadable on a passwordless gnome-keyring
  /// collection (see `encodeLinuxKeyringValue`). Such a collection can still
  /// hold the legacy item in memory until a write makes it reload the file,
  /// after which the next write rebuilds the item from nothing. Entries lost
  /// that way are restored from the snapshot read here. Does nothing on other
  /// platforms.
  Future<void> encodeLegacyLinuxKeyringValues() {
    if (!encodesLinuxKeyringValues) return Future.value();
    return _secretMutationLock.run(() async {
      final storages = identical(_mnemonicStorage, _storage)
          ? [_storage]
          : [_storage, _mnemonicStorage];
      for (final storage in storages) {
        final stored = await _runStorageOperation(
          'read legacy keyring values', // l10n-ignore: storage diagnostic label
          storage.readAll,
        );
        if (!stored.values.any(linuxKeyringValueNeedsEncoding)) continue;
        final encoded = stored.map(
          (key, value) => MapEntry(
            key,
            linuxKeyringValueNeedsEncoding(value)
                ? encodeLinuxKeyringValue(value)
                : value,
          ),
        );
        Future<void> store(String key) => _runStorageOperation(
          'write encoded keyring value "$key"', // l10n-ignore: storage diagnostic label
          () => storage.write(key: key, value: encoded[key]),
        );
        for (final key in encoded.keys) {
          if (encoded[key] != stored[key]) await store(key);
        }
        // Every stored value is escape-free by now, so these restores cannot
        // make the item unreadable again.
        final migrated = await _runStorageOperation(
          'read encoded keyring values', // l10n-ignore: storage diagnostic label
          storage.readAll,
        );
        for (final key in encoded.keys) {
          if (migrated[key] != encoded[key]) await store(key);
        }
      }
    });
  }

  Future<String> getOrCreateIronwoodMigrationPendingTxSaltBase64({
    required String network,
    required String accountUuid,
  }) {
    return _secretMutationLock.run(() async {
      final key = ironwoodMigrationPendingTxSaltKey(
        network: network,
        accountUuid: accountUuid,
      );
      final existing = await readPlain(key);
      if (existing != null && existing.isNotEmpty) {
        return existing;
      }

      final generated = base64Encode(_randomBytes(16));
      await writePlain(key, generated);
      return generated;
    });
  }

  Future<String?> readString(String key) async {
    return _runStorageOperation(
      'read "$key"', // l10n-ignore: storage diagnostic label
      () => _readValue(_storage, key),
    ); // l10n-ignore: storage diagnostic label
  }

  Future<String?> readSecretStringWithOptions(
    String key, {
    bool requireUnlockedSession = false,
  }) {
    final generation = sessionGeneration;
    return _secretMutationLock.run(() async {
      _checkSessionGeneration(generation);
      if (_shouldSkipLockedSecretRead(requireUnlockedSession)) return null;
      final raw = await _runStorageOperation(
        'read secret "$key"', // l10n-ignore: storage diagnostic label
        () => _readValue(_storage, key),
      );
      return _decryptStoredSecretString(
        raw,
        key: key,
        requireUnlockedSession: requireUnlockedSession,
        generation: generation,
      );
    });
  }

  Future<String?> readAccountMnemonic(
    String accountUuid, {
    bool requireUnlockedSession = false,
  }) {
    final generation = sessionGeneration;
    return _secretMutationLock.run(() async {
      _checkSessionGeneration(generation);
      if (_shouldSkipLockedSecretRead(requireUnlockedSession)) return null;
      final key = _accountMnemonicKey(accountUuid);
      final raw = await _runStorageOperation(
        'read account mnemonic "$accountUuid"', // l10n-ignore: storage diagnostic label
        () => _readValue(_mnemonicStorage, key),
      );
      final storedValue = await _decryptStoredSecretString(
        raw,
        key: key,
        requireUnlockedSession: requireUnlockedSession,
        generation: generation,
      );
      _checkSessionGeneration(generation);
      return storedValue == null
          ? null
          : SoftwareWalletSecret.decode(storedValue).mnemonic;
    });
  }

  /// Checks for a recovery candidate without decrypting its ciphertext.
  Future<bool> hasEncryptedAccountMnemonic(String accountUuid) async {
    final key = _accountMnemonicKey(accountUuid);
    final raw = await _runStorageOperation(
      'check account mnemonic', // l10n-ignore: storage diagnostic label
      () => _readValue(_mnemonicStorage, key),
    );
    return raw != null && _isEncryptedPayload(raw);
  }

  Future<SoftwareWalletSecret?> readAccountSoftwareWalletSecret(
    String accountUuid, {
    bool requireUnlockedSession = false,
  }) {
    final generation = sessionGeneration;
    return _secretMutationLock.run(() async {
      _checkSessionGeneration(generation);
      if (_shouldSkipLockedSecretRead(requireUnlockedSession)) return null;
      final key = _accountMnemonicKey(accountUuid);
      final raw = await _runStorageOperation(
        'read account software wallet secret "$accountUuid"', // l10n-ignore: storage diagnostic label
        () => _readValue(_mnemonicStorage, key),
      );
      final storedValue = await _decryptStoredSecretString(
        raw,
        key: key,
        requireUnlockedSession: requireUnlockedSession,
        generation: generation,
      );
      _checkSessionGeneration(generation);
      return storedValue == null
          ? null
          : SoftwareWalletSecret.decode(storedValue);
    });
  }

  Future<Uint8List?> readAccountMnemonicBytes(
    String accountUuid, {
    bool requireUnlockedSession = false,
  }) {
    final generation = sessionGeneration;
    return _secretMutationLock.run(() async {
      _checkSessionGeneration(generation);
      if (_shouldSkipLockedSecretRead(requireUnlockedSession)) return null;
      final key = _accountMnemonicKey(accountUuid);
      final raw = await _runStorageOperation(
        'read account mnemonic bytes "$accountUuid"', // l10n-ignore: storage diagnostic label
        () => _readValue(_mnemonicStorage, key),
      );
      return _decryptStoredSecretBytes(
        raw,
        key: key,
        requireUnlockedSession: requireUnlockedSession,
        generation: generation,
      );
    });
  }

  /// Reads the voting hotkey for an account and round.
  ///
  /// Hotkeys are session secrets, so callers must have an unlocked wallet
  /// session. A locked session returns `null` instead of touching platform
  /// secure storage.
  Future<List<int>?> readVotingHotkey({
    required String accountUuid,
    required String roundId,
  }) async {
    final generation = sessionGeneration;
    final encoded = await readSecretStringWithOptions(
      votingHotkeyStorageKey(accountUuid: accountUuid, roundId: roundId),
      requireUnlockedSession: true,
    );
    _checkSessionGeneration(generation);
    if (encoded == null || encoded.isEmpty) return null;
    return base64Decode(encoded);
  }

  Future<void> writeString(String key, String value) async {
    await _runStorageOperation(
      'write "$key"', // l10n-ignore: storage diagnostic label
      () => _writeValue(_storage, key, value),
    );
  }

  Future<void> writeSecretString(String key, String value) {
    final generation = sessionGeneration;
    return _secretMutationLock.run(() async {
      _checkSessionGeneration(generation);
      final payload = await _encryptSecretString(value, generation);
      final label =
          'write secret "$key"'; // l10n-ignore: storage diagnostic label
      await _runStorageOperation(label, () async {
        _checkSessionGeneration(generation);
        await _writeValue(_storage, key, payload);
      });
    });
  }

  Future<void> writeAccountMnemonic(
    String accountUuid,
    String mnemonic, {
    String bip39Passphrase = '',
  }) {
    final generation = sessionGeneration;
    return _secretMutationLock.run(() async {
      _checkSessionGeneration(generation);
      final storedValue = SoftwareWalletSecret(
        mnemonic: mnemonic,
        bip39Passphrase: bip39Passphrase,
      ).encodeForStorage();
      final key = _accountMnemonicKey(accountUuid);
      final payload = await _encryptSecretString(storedValue, generation);
      _checkSessionGeneration(generation);
      await _runStorageOperation(
        'write account mnemonic "$accountUuid"', // l10n-ignore: storage diagnostic label
        () {
          _checkSessionGeneration(generation);
          return _writeValue(_mnemonicStorage, key, payload);
        },
      );
    });
  }

  /// Stores a voting hotkey as an encrypted secret for an account and round.
  Future<void> writeVotingHotkey({
    required String accountUuid,
    required String roundId,
    required List<int> hotkey,
  }) {
    return writeSecretString(
      votingHotkeyStorageKey(accountUuid: accountUuid, roundId: roundId),
      base64Encode(hotkey),
    );
  }

  /// Removes one voting hotkey for an account and round.
  Future<void> deleteVotingHotkey({
    required String accountUuid,
    required String roundId,
  }) {
    return delete(
      votingHotkeyStorageKey(accountUuid: accountUuid, roundId: roundId),
    );
  }

  /// Removes every voting hotkey for an account.
  Future<void> deleteVotingHotkeysForAccount(String accountUuid) {
    return _secretMutationLock.run(() async {
      final prefix = _votingHotkeyAccountPrefix(accountUuid);
      final storedValues = await _runStorageOperation(
        'read voting hotkeys for account "$accountUuid"', // l10n-ignore: storage diagnostic label
        () => _readAllValues(_storage),
      );
      for (final key in storedValues.keys.toList(growable: false)) {
        if (!key.startsWith(prefix)) continue;
        await _runStorageOperation(
          'delete voting hotkey "$key"', // l10n-ignore: storage diagnostic label
          () => _storage.delete(key: key),
        );
      }
    });
  }

  Future<void> delete(String key) async {
    if (key.startsWith(_accountMnemonicKeyPrefix)) {
      await _secretMutationLock.run(() async {
        await _runStorageOperation(
          'delete account mnemonic "$key"', // l10n-ignore: storage diagnostic label
          () => _mnemonicStorage.delete(key: key),
        );
        await _deleteLegacyAccountMnemonicBestEffort(key);
      });
      return;
    }
    if (key.startsWith(_votingHotkeyKeyPrefix) ||
        key == kPaymentLinkRecoveryStorageKey ||
        key == kPaymentLinkReceivedStorageKey ||
        key == kPendingAccountMnemonicStorageKey) {
      await _secretMutationLock.run(() async {
        await _runStorageOperation(
          'delete "$key"', // l10n-ignore: storage diagnostic label
          () => _storage.delete(key: key),
        );
      });
      return;
    }
    await _runStorageOperation(
      'delete "$key"', // l10n-ignore: storage diagnostic label
      () => _storage.delete(key: key),
    );
  }

  Future<void> deleteAccountMnemonic(String accountUuid) {
    final key = _accountMnemonicKey(accountUuid);
    return _secretMutationLock.run(() async {
      await _runStorageOperation(
        'delete account mnemonic "$accountUuid"', // l10n-ignore: storage diagnostic label
        () => _mnemonicStorage.delete(key: key),
      );
      await _deleteLegacyAccountMnemonicBestEffort(key);
    });
  }

  Future<({String dbName, bool startFresh})?> pendingIosWalletReset() async {
    final value = await readPlain(_iosWalletResetPendingKey);
    if (value == null) return null;
    if (value.startsWith(_iosStartFreshResetPrefix)) {
      return (
        dbName: value.substring(_iosStartFreshResetPrefix.length),
        startFresh: true,
      );
    }
    return (dbName: value, startFresh: false);
  }

  Future<void> resetRetainedIosWallet(
    String dbName, {
    required Future<void> Function() clearNetworkPrivacy,
  }) =>
      _resetIosWallet(dbName, startFresh: true, afterWipe: clearNetworkPrivacy);

  Future<void> resetUnrecoverableIosWallet(
    String dbName, {
    Future<void> Function()? clearBiometricCredential,
  }) => _resetIosWallet(
    dbName,
    startFresh: false,
    clearBiometricCredential: clearBiometricCredential,
  );

  // Both iOS stores use the same device-only Keychain service. Keep the DB
  // name in the journal until all deletes finish so bootstrap can safely retry
  // after the account records or the original DB name have been removed.
  Future<void> _resetIosWallet(
    String dbName, {
    required bool startFresh,
    Future<void> Function()? clearBiometricCredential,
    Future<void> Function()? afterWipe,
  }) => _secretMutationLock.run(() async {
    clearSessionPassword();
    final values = await _runStorageOperation(
      'read iOS wallet reset items', // l10n-ignore: storage diagnostic label
      () => _readAllValues(_storage),
    );
    if (!startFresh) {
      for (final entry in values.entries) {
        if (entry.key.startsWith(_accountMnemonicKeyPrefix) &&
            !_isEncryptedPayload(entry.value)) {
          throw const FormatException(
            'Unrecognized iOS wallet mnemonic format.',
          );
        }
      }
    }
    await writePlain(
      _iosWalletResetPendingKey,
      startFresh ? '$_iosStartFreshResetPrefix$dbName' : dbName,
    );
    await clearBiometricCredential?.call();
    final preservedKeys = startFresh
        ? const {kAppLanguageKey}
        : _iosRetainedDevicePreferences;
    for (final key in values.keys.toList(growable: false)) {
      if (key != _iosWalletResetPendingKey && !preservedKeys.contains(key)) {
        await _runStorageOperation(
          'clear iOS wallet item', // l10n-ignore: storage diagnostic label
          () => _storage.delete(key: key),
        );
      }
    }
    await afterWipe?.call();
    await delete(_iosWalletResetPendingKey);
  });

  static const _iosRetainedDevicePreferences = {
    kThemeModeKey,
    kAppLanguageKey,
    kPrivacyModeEnabledKey,
    kPrivacyModeRevealPendingKey,
    kHideBalanceOnUnlockKey,
    kSyncKeepAwakeEnabledKey,
    kSyncKeepAwakePromptSeenKey,
    kFlipToHideBalanceEnabledKey,
    kZcashExplorerUrlKey,
  };

  Future<void> deleteAll() {
    clearSessionPassword();
    return _secretMutationLock.run(() async {
      await _runStorageOperation(
        'delete all', // l10n-ignore: storage diagnostic label
        _storage.deleteAll,
      ); // l10n-ignore: storage diagnostic label
      if (!identical(_mnemonicStorage, _storage)) {
        await _runStorageOperation(
          'delete all account mnemonics', // l10n-ignore: storage diagnostic label
          _mnemonicStorage.deleteAll,
        );
      }
      clearSessionPassword();
    });
  }

  Future<String?> readPlain(String key) {
    return _runStorageOperation(
      'read "$key"', // l10n-ignore: storage diagnostic label
      () => _readValue(_storage, key),
    ); // l10n-ignore: storage diagnostic label
  }

  Future<void> writePlain(String key, String value) {
    return _runStorageOperation(
      'write "$key"', // l10n-ignore: storage diagnostic label
      () => _writeValue(_storage, key, value),
    );
  }

  /// Deletes plain storage entries whose keys start with [prefix].
  ///
  /// Secret values that use the mnemonic or voting hotkey storage helpers should
  /// keep using their dedicated deletion paths.
  Future<void> deletePlainKeysWithPrefix(String prefix) async {
    if (prefix.isEmpty) return;
    final storedValues = await _runStorageOperation(
      'read keys with prefix "$prefix"', // l10n-ignore: storage diagnostic label
      () => _readAllValues(_storage),
    );
    for (final key in storedValues.keys.toList(growable: false)) {
      if (!key.startsWith(prefix)) continue;
      await _runStorageOperation(
        'delete "$key"', // l10n-ignore: storage diagnostic label
        () => _storage.delete(key: key),
      );
    }
  }

  Future<bool> isPasswordConfigured() async {
    final verifier = await readPlain(_passwordVerifierKey);
    final salt = await readPlain(_passwordVerifierSaltKey);
    return verifier != null &&
        verifier.isNotEmpty &&
        salt != null &&
        salt.isNotEmpty;
  }

  Future<void> configurePassword(String password) async {
    final generation = authenticationGeneration;
    final issue = requiredWalletPasswordPolicyIssue(password);
    if (issue != null) {
      throw PasswordPolicyViolation(issue);
    }
    final salt = _randomBytes(16);
    final saltBase64 = base64Encode(salt);
    final verifier = await _derivePasswordVerifier(password, saltBase64);
    _checkAuthenticationGeneration(generation);
    await writePlain(_passwordVerifierSaltKey, saltBase64);
    await writePlain(_passwordVerifierKey, verifier);
    // Finish the durable writes even if the UI locks while native storage waits.
    if (isAuthenticationGenerationCurrent(generation)) {
      setSessionPassword(password);
    }
  }

  /// Rotates the wallet password and re-encrypts every app-managed secret.
  ///
  /// Account mnemonics, voting hotkeys, and payment-link recovery records are
  /// encrypted with the wallet password, but they may live in different secure
  /// storage backends.
  Future<bool> changePassword({
    required String currentPassword,
    required String newPassword,
  }) {
    final generation = authenticationGeneration;
    // Secret writes and password rotation share one lock so a mnemonic cannot
    // be encrypted with the old key after rotation has taken its key snapshot.
    return _secretMutationLock.run(() async {
      _checkAuthenticationGeneration(generation);
      final existingRecoveryRecord = await readPlain(
        _passwordRotationInProgressKey,
      );
      // Defense in depth: bootstrap normally reports this state, but password
      // changes must still refuse to overwrite the sticky failure marker.
      if (existingRecoveryRecord != null &&
          _isRollbackFailedRotationRecord(existingRecoveryRecord)) {
        throw const PasswordRotationRecoveryFailedException();
      }
      if (!isWalletPasswordValid(currentPassword)) {
        return false;
      }
      if (currentPassword == newPassword) {
        throw PasswordPolicyViolation(PasswordPolicyIssue.mustDiffer);
      }
      final newPasswordIssue = requiredWalletPasswordPolicyIssue(newPassword);
      if (newPasswordIssue != null) {
        throw PasswordPolicyViolation(newPasswordIssue);
      }

      final isCurrentPasswordValid = await _verifyPasswordOnly(
        currentPassword,
        generation,
      );
      _checkAuthenticationGeneration(generation);
      if (!isCurrentPasswordValid) {
        return false;
      }

      final (rotation, rollbackSnapshot) = await _preparePasswordRotation(
        currentPassword: currentPassword,
        newPassword: newPassword,
      );
      _checkAuthenticationGeneration(generation);
      await writePlain(_passwordRotationInProgressKey, rotation.serialize());

      try {
        await _writeRotatedPasswordState(rotation);
      } catch (error, stackTrace) {
        await _rollbackPasswordRotation(
          rollbackSnapshot,
          currentPassword,
          generation,
        );
        Error.throwWithStackTrace(error, stackTrace);
      }

      if (isAuthenticationGenerationCurrent(generation)) {
        setSessionPassword(newPassword);
      }
      await _deleteRotationRecordBestEffort();

      return true;
    });
  }

  // Recovery publishes the prepared credential and DB through one journal.
  // Preparing this payload leaves the existing verifier and ciphertext active.
  Future<String> prepareIosRecoveryPasswordRotation({
    required String newPassword,
    required int generation,
    required Iterable<String> recoveredAccountUuids,
  }) => _secretMutationLock.run(() async {
    _checkAuthenticationGeneration(generation);
    final currentPassword = requireSessionPasswordForNativeSecretUse();
    if (await readPlain(_passwordRotationInProgressKey) != null) {
      throw const PasswordRotationRecoveryFailedException();
    }
    final (rotation, _) = await _preparePasswordRotation(
      currentPassword: currentPassword,
      newPassword: newPassword,
      requiredMnemonicKeys: recoveredAccountUuids
          .map(_accountMnemonicKey)
          .toSet(),
    );
    _checkAuthenticationGeneration(generation);
    return rotation.serialize();
  });

  Future<void> applyIosRecoveryPasswordRotation(String record) =>
      _secretMutationLock.run(() async {
        final rotation = _PasswordRotationRecord.tryParse(record);
        if (rotation == null) {
          throw StateError('Invalid iOS recovery password rotation.');
        }
        await _writeRotatedPasswordState(rotation);
      });

  Future<(_PasswordRotationRecord, _PasswordRotationRollbackSnapshot)>
  _preparePasswordRotation({
    required String currentPassword,
    required String newPassword,
    Set<String>? requiredMnemonicKeys,
  }) async {
    final oldVerifierSalt = await readPlain(_passwordVerifierSaltKey);
    final oldVerifier = await readPlain(_passwordVerifierKey);
    final secretSaltBase64 = await _getOrCreateSaltBase64();
    final migration = await _migrateAccountMnemonicsAfterUnlockLocked();
    if (!migration.legacyCleanupComplete) {
      throw StateError(
        'Failed to migrate account mnemonics before password rotation.',
      );
    }
    final storedValues = await _runStorageOperation(
      'read all account mnemonics', // l10n-ignore: storage diagnostic label
      () => _readAllValues(_mnemonicStorage),
    );
    if (requiredMnemonicKeys != null &&
        !requiredMnemonicKeys.every(storedValues.containsKey)) {
      throw StateError('A recovered wallet mnemonic is missing.');
    }
    final rotatedSecrets = <_PasswordRotationEntry>[];
    final rollbackSecrets = <_PasswordRotationRollbackEntry>[];

    for (final entry in storedValues.entries) {
      if (!entry.key.startsWith(_accountMnemonicKeyPrefix)) continue;
      // A recovery can exclude an unreadable old account. Keep its bytes
      // intact and require every account in the replacement DB to rotate.
      final mustRotate = requiredMnemonicKeys?.contains(entry.key) ?? true;

      if (!_isEncryptedPayload(entry.value)) {
        if (!mustRotate) continue;
        throw StateError(
          'Failed to parse secure-storage value for "${entry.key}".',
        );
      }

      final Uint8List clearText;
      try {
        clearText = await _decryptPayloadBytesForKey(
          entry.key,
          entry.value,
          currentPassword,
          secretSaltBase64,
        );
      } on StateError {
        if (mustRotate) rethrow;
        continue;
      }
      final rotatedValue = await _encryptBytesWithPassword(
        clearText,
        newPassword,
        secretSaltBase64,
      );
      rotatedSecrets.add(
        _PasswordRotationEntry(key: entry.key, rotatedValue: rotatedValue),
      );
      rollbackSecrets.add(
        _PasswordRotationRollbackEntry(
          key: entry.key,
          originalValue: entry.value,
        ),
      );
    }
    final appManagedSecretValues = await _runStorageOperation(
      'read all app-managed secrets', // l10n-ignore: storage diagnostic label
      () => _readAllValues(_storage),
    );
    for (final entry in appManagedSecretValues.entries) {
      if (!_isAppManagedGeneralSecretKey(entry.key)) continue;

      if (!_isEncryptedPayload(entry.value)) {
        throw StateError(
          'Failed to parse secure-storage value for "${entry.key}".',
        );
      }

      final clearText = await _decryptPayloadBytesForKey(
        entry.key,
        entry.value,
        currentPassword,
        secretSaltBase64,
      );
      final rotatedValue = await _encryptBytesWithPassword(
        clearText,
        newPassword,
        secretSaltBase64,
      );
      rotatedSecrets.add(
        _PasswordRotationEntry(key: entry.key, rotatedValue: rotatedValue),
      );
      rollbackSecrets.add(
        _PasswordRotationRollbackEntry(
          key: entry.key,
          originalValue: entry.value,
        ),
      );
    }

    final newVerifierSalt = _randomBytes(16);
    final newVerifierSaltBase64 = base64Encode(newVerifierSalt);
    final newVerifier = await _derivePasswordVerifier(
      newPassword,
      newVerifierSaltBase64,
    );

    final rotation = _PasswordRotationRecord(
      newVerifierSalt: newVerifierSaltBase64,
      newVerifier: newVerifier,
      entries: rotatedSecrets,
    );
    final rollbackSnapshot = _PasswordRotationRollbackSnapshot(
      oldVerifierSalt: oldVerifierSalt,
      oldVerifier: oldVerifier,
      entries: rollbackSecrets,
    );
    return (rotation, rollbackSnapshot);
  }

  /// Stable secure-storage key for one account's hotkey in one voting round.
  static String votingHotkeyStorageKey({
    required String accountUuid,
    required String roundId,
  }) {
    return '${_votingHotkeyAccountPrefix(accountUuid)}$roundId';
  }

  static String _votingHotkeyAccountPrefix(String accountUuid) {
    return '$_votingHotkeyKeyPrefix${accountUuid}_';
  }

  static String ironwoodMigrationPendingTxSaltKey({
    required String network,
    required String accountUuid,
  }) {
    return '$_ironwoodMigrationPendingTxSaltKeyPrefix${network}_$accountUuid';
  }

  Future<void> recoverInterruptedPasswordRotation() async {
    final raw = await readPlain(_passwordRotationInProgressKey);
    if (raw == null || raw.isEmpty) return;
    if (_isRollbackFailedRotationRecord(raw)) {
      throw const PasswordRotationRecoveryFailedException();
    }

    final rotation = _PasswordRotationRecord.tryParse(raw);
    if (rotation == null) {
      await delete(_passwordRotationInProgressKey);
      throw StateError('Password rotation recovery record is invalid.');
    }

    await _writeRotatedPasswordState(rotation);
    await _deleteRotationRecordBestEffort();
    clearSessionPassword();
  }

  Future<void> clearPasswordConfiguration({
    bool requireNoAccountMnemonics = false,
  }) {
    clearSessionPassword();
    return _secretMutationLock.run(() async {
      if (requireNoAccountMnemonics) {
        final values = await _runStorageOperation(
          'verify unfinished wallet credentials', // l10n-ignore: storage diagnostic label
          () => _readAllValues(_mnemonicStorage),
        );
        if (values.keys.any(
          (key) => key.startsWith(_accountMnemonicKeyPrefix),
        )) {
          throw StateError('An account mnemonic is still present.');
        }
      }
      // Remove abandoned recovery material before its decryption credential.
      // A failed delete must not leave an old journal beside a new password.
      await _runStorageOperation(
        'delete pending account mnemonic', // l10n-ignore: storage diagnostic label
        () => _storage.delete(key: kPendingAccountMnemonicStorageKey),
      );
      await _runStorageOperation(
        'delete password verifier salt', // l10n-ignore: storage diagnostic label
        () => _storage.delete(key: _passwordVerifierSaltKey),
      );
      await _runStorageOperation(
        'delete password verifier', // l10n-ignore: storage diagnostic label
        () => _storage.delete(key: _passwordVerifierKey),
      );
      await _runStorageOperation(
        'delete password rotation record', // l10n-ignore: storage diagnostic label
        () => _storage.delete(key: _passwordRotationInProgressKey),
      );
      // Keep the start marker until all credential and journal deletes finish,
      // so startup can repeat cleanup if the process exits during a delete.
      await _runStorageOperation(
        'delete gift wallet setup start marker', // l10n-ignore: storage diagnostic label
        () => _storage.delete(key: kGiftWalletSetupStartedStorageKey),
      );
      clearSessionPassword();
    });
  }

  /// Checks the wallet password without opening or refreshing the encrypted
  /// storage session. Use this for in-app re-authentication prompts where the
  /// wallet is already unlocked and callers only need a fresh password check.
  Future<bool> verifyPasswordOnly(String password) async {
    final generation = authenticationGeneration;
    // A rotation must finish before an access gate reads its verifier. The
    // rotation itself uses the locked helper below to avoid re-entering its lock.
    final pendingMutation = _secretMutationLock.pendingCompletion;
    if (pendingMutation != null) await pendingMutation;
    _checkAuthenticationGeneration(generation);
    return _verifyPasswordOnly(password, generation);
  }

  Future<bool> _verifyPasswordOnly(String password, int generation) async {
    if (!isWalletPasswordValid(password)) {
      return false;
    }
    final encodedSalt = await readPlain(_passwordVerifierSaltKey);
    _checkAuthenticationGeneration(generation);
    final storedVerifier = await readPlain(_passwordVerifierKey);
    _checkAuthenticationGeneration(generation);
    if (encodedSalt == null ||
        encodedSalt.isEmpty ||
        storedVerifier == null ||
        storedVerifier.isEmpty) {
      return false;
    }

    final derived = await _derivePasswordVerifier(password, encodedSalt);
    _checkAuthenticationGeneration(generation);
    return derived == storedVerifier;
  }

  Future<bool> verifyPassword(String password) async {
    // Start a new unlock attempt before the first await. Even a later rejected
    // attempt must prevent an older pending attempt from opening the session.
    clearSessionPassword();
    final generation = authenticationGeneration;
    final isMatch = await verifyPasswordOnly(password);
    _checkAuthenticationGeneration(generation);
    if (isMatch) {
      // This request already owns the generation allocated above.
      _sessionPassword = password;
      try {
        final migratedForRead = await migrateAccountMnemonicsAfterUnlock();
        _checkAuthenticationGeneration(generation);
        if (!migratedForRead) {
          clearSessionPassword();
          return false;
        }
      } on SecureStorageSessionChangedException {
        rethrow;
      } catch (error, stackTrace) {
        _checkAuthenticationGeneration(generation);
        clearSessionPassword();
        debugPrint(
          'AppSecureStore: failed to migrate account mnemonics after unlock: '
          '$error\n$stackTrace',
        );
        return false;
      }
    }
    return isMatch;
  }

  Future<bool> migrateAccountMnemonicsAfterUnlock() {
    return _secretMutationLock.run(() async {
      final migration = await _migrateAccountMnemonicsAfterUnlockLocked();
      return migration.mnemonicsAvailable;
    });
  }

  void setSessionPassword(String password) {
    _authenticationGeneration++;
    if (enforcesSessionGeneration) _sessionGeneration++;
    _sessionPassword = password;
  }

  void clearSessionPassword() {
    _authenticationGeneration++;
    if (enforcesSessionGeneration) _sessionGeneration++;
    _sessionPassword = null;
  }

  Future<T> _runStorageOperation<T>(
    String operation,
    Future<T> Function() body,
  ) async {
    try {
      return await (_keyringCoordinator?.runStorageOperation(
            () => _diagnostics.trace(operation, body),
            isRead: operation.startsWith('read '),
          ) ??
          _diagnostics.trace(operation, body));
    } on SecureStorageSessionChangedException {
      rethrow;
    } on SecureStorageUnavailableException {
      rethrow;
    } on PlatformException catch (error, stackTrace) {
      Error.throwWithStackTrace(
        SecureStorageUnavailableException(operation: operation, cause: error),
        stackTrace,
      );
    } on Exception catch (error, stackTrace) {
      // FFI-backed platforms can surface native and file-system exceptions
      // directly instead of wrapping them in PlatformException.
      Error.throwWithStackTrace(
        SecureStorageUnavailableException(operation: operation, cause: error),
        stackTrace,
      );
    }
  }

  /// Reads [key] from [storage], decoding a Linux keyring codec value.
  Future<String?> _readValue(FlutterSecureStorage storage, String key) async {
    final stored = await storage.read(key: key);
    if (stored == null || !encodesLinuxKeyringValues) return stored;
    return decodeLinuxKeyringValue(stored);
  }

  /// Writes [value] to [storage], encoding it for the Linux keyring.
  Future<void> _writeValue(
    FlutterSecureStorage storage,
    String key,
    String value,
  ) {
    return storage.write(
      key: key,
      value: encodesLinuxKeyringValues ? encodeLinuxKeyringValue(value) : value,
    );
  }

  /// Reads every entry of [storage], decoding Linux keyring codec values.
  Future<Map<String, String>> _readAllValues(
    FlutterSecureStorage storage,
  ) async {
    final stored = await storage.readAll();
    if (!encodesLinuxKeyringValues) return stored;
    return stored.map(
      (key, value) => MapEntry(key, decodeLinuxKeyringValue(value)),
    );
  }

  bool _shouldSkipLockedSecretRead(bool requireUnlockedSession) {
    return requireUnlockedSession && !hasSessionPassword;
  }

  Future<String?> _decryptStoredSecretString(
    String? raw, {
    required String key,
    required bool requireUnlockedSession,
    required int generation,
  }) async {
    _checkSessionGeneration(generation);
    if (requireUnlockedSession && !hasSessionPassword) {
      return null;
    }
    if (!hasSessionPassword) {
      throw StateError('Secret storage requires an unlocked session.');
    }
    if (raw == null || raw.isEmpty) return null;

    if (!_isEncryptedPayload(raw)) {
      return null;
    }

    final saltBase64 = await _getOrCreateSaltBase64(generation: generation);
    _checkSessionGeneration(generation);
    final secret = await _decryptPayloadForKey(
      key,
      raw,
      _sessionPassword!,
      saltBase64,
    );
    _checkSessionGeneration(generation);
    return secret;
  }

  Future<Uint8List?> _decryptStoredSecretBytes(
    String? raw, {
    required String key,
    required bool requireUnlockedSession,
    required int generation,
  }) async {
    _checkSessionGeneration(generation);
    if (requireUnlockedSession && !hasSessionPassword) {
      return null;
    }
    if (!hasSessionPassword) {
      throw StateError('Secret storage requires an unlocked session.');
    }
    if (raw == null || raw.isEmpty) return null;

    if (!_isEncryptedPayload(raw)) {
      return null;
    }

    final saltBase64 = await _getOrCreateSaltBase64(generation: generation);
    _checkSessionGeneration(generation);
    final secret = await _decryptPayloadBytesForKey(
      key,
      raw,
      _sessionPassword!,
      saltBase64,
    );
    if (!isSessionGenerationCurrent(generation)) {
      _zeroizeList(secret);
      throw const SecureStorageSessionChangedException();
    }
    return secret;
  }

  Future<String> _encryptSecretString(String value, int generation) async {
    _checkSessionGeneration(generation);
    final password = _sessionPassword;
    if (password == null) {
      throw StateError('Secret storage requires an unlocked session.');
    }
    final saltBase64 = await _getOrCreateSaltBase64(generation: generation);
    _checkSessionGeneration(generation);
    final encrypted = await _encryptStringWithPassword(
      value,
      password,
      saltBase64,
    );
    _checkSessionGeneration(generation);
    return encrypted;
  }

  Future<String> _encryptStringWithPassword(
    String value,
    String password,
    String saltBase64,
  ) async {
    return _encryptBytesWithPassword(utf8.encode(value), password, saltBase64);
  }

  Future<String> _encryptBytesWithPassword(
    List<int> clearText,
    String password,
    String saltBase64,
  ) async {
    try {
      return await rust_secret.encryptSecretPayload(
        plainBytes: clearText,
        password: password,
        saltBase64: saltBase64,
      );
    } finally {
      _zeroizeList(clearText);
    }
  }

  Future<_AccountMnemonicMigrationResult>
  _migrateAccountMnemonicsAfterUnlockLocked() async {
    if (!_usesSeparateMacOsMnemonicStorage ||
        identical(_mnemonicStorage, _storage)) {
      return _AccountMnemonicMigrationResult.complete;
    }
    if (await readPlain(_accountMnemonicMigrationCompleteKey) == 'true') {
      return _AccountMnemonicMigrationResult.complete;
    }

    final legacyValues = await _runStorageOperation(
      'read legacy secure storage values', // l10n-ignore: storage diagnostic label
      () => _readAllValues(_storage),
    );
    var mnemonicsAvailable = true;
    var legacyCleanupComplete = true;
    for (final entry in legacyValues.entries) {
      if (!_isAccountMnemonicKey(entry.key)) continue;

      try {
        final existing = await _runStorageOperation(
          'read migrated account mnemonic "${entry.key}"', // l10n-ignore: storage diagnostic label
          () => _readValue(_mnemonicStorage, entry.key),
        );
        if (existing == null) {
          await _runStorageOperation(
            'write migrated account mnemonic "${entry.key}"', // l10n-ignore: storage diagnostic label
            () => _writeValue(_mnemonicStorage, entry.key, entry.value),
          );
        }
      } catch (error, stackTrace) {
        mnemonicsAvailable = false;
        legacyCleanupComplete = false;
        debugPrint(
          'AppSecureStore: failed to copy account mnemonic "${entry.key}": '
          '$error\n$stackTrace',
        );
        continue;
      }

      try {
        await _runStorageOperation(
          'delete legacy account mnemonic "${entry.key}"', // l10n-ignore: storage diagnostic label
          () => _storage.delete(key: entry.key),
        );
      } catch (error, stackTrace) {
        legacyCleanupComplete = false;
        debugPrint(
          'AppSecureStore: failed to delete legacy account mnemonic '
          '"${entry.key}": '
          '$error\n$stackTrace',
        );
      }
    }
    if (legacyCleanupComplete) {
      try {
        await writePlain(_accountMnemonicMigrationCompleteKey, 'true');
      } catch (error, stackTrace) {
        debugPrint(
          'AppSecureStore: failed to mark account mnemonic migration complete: '
          '$error\n$stackTrace',
        );
      }
    }
    return _AccountMnemonicMigrationResult(
      mnemonicsAvailable: mnemonicsAvailable,
      legacyCleanupComplete: legacyCleanupComplete,
    );
  }

  Future<void> _deleteLegacyAccountMnemonicBestEffort(String key) async {
    if (!_usesSeparateMacOsMnemonicStorage ||
        identical(_mnemonicStorage, _storage)) {
      return;
    }
    try {
      await _runStorageOperation(
        'delete legacy account mnemonic "$key"', // l10n-ignore: storage diagnostic label
        () => _storage.delete(key: key),
      );
    } catch (error, stackTrace) {
      debugPrint(
        'AppSecureStore: failed to delete legacy account mnemonic "$key": '
        '$error\n$stackTrace',
      );
    }
  }

  Future<String> _decryptPayloadForKey(
    String key,
    String payloadJson,
    String password,
    String saltBase64,
  ) async {
    try {
      final clearText = await rust_secret.decryptSecretPayload(
        payloadJson: payloadJson,
        password: password,
        saltBase64: saltBase64,
      );
      try {
        return utf8.decode(clearText);
      } finally {
        _zeroizeList(clearText);
      }
    } catch (error, stackTrace) {
      Error.throwWithStackTrace(
        StateError('Failed to decrypt secure-storage value for "$key": $error'),
        stackTrace,
      );
    }
  }

  Future<Uint8List> _decryptPayloadBytesForKey(
    String key,
    String payloadJson,
    String password,
    String saltBase64,
  ) async {
    try {
      return await rust_secret.decryptSecretPayload(
        payloadJson: payloadJson,
        password: password,
        saltBase64: saltBase64,
      );
    } catch (error, stackTrace) {
      Error.throwWithStackTrace(
        StateError('Failed to decrypt secure-storage value for "$key": $error'),
        stackTrace,
      );
    }
  }

  Future<String> _derivePasswordVerifier(String password, String saltBase64) {
    return rust_secret.deriveSecretPasswordVerifier(
      password: password,
      saltBase64: saltBase64,
    );
  }

  void _zeroizeList(List<int> value) {
    try {
      value.fillRange(0, value.length, 0);
    } catch (_) {
      // Best effort only: FFI/generated calls may return fixed or
      // unmodifiable list views.
    }
  }

  Future<void> _writeRotatedPasswordState(
    _PasswordRotationRecord rotation,
  ) async {
    for (final entry in rotation.entries) {
      await _runStorageOperation(
        'write rotated secret "${entry.key}"', // l10n-ignore: storage diagnostic label
        () => _writeValue(
          _encryptedSecretStorageForKey(entry.key),
          entry.key,
          entry.rotatedValue,
        ),
      );
    }
    await writePlain(_passwordVerifierSaltKey, rotation.newVerifierSalt);
    await writePlain(_passwordVerifierKey, rotation.newVerifier);
  }

  Future<void> _rollbackPasswordRotation(
    _PasswordRotationRollbackSnapshot rollback,
    String currentPassword,
    int generation,
  ) async {
    try {
      for (final entry in rollback.entries) {
        await _runStorageOperation(
          'restore secret "${entry.key}"', // l10n-ignore: storage diagnostic label
          () => _writeValue(
            _encryptedSecretStorageForKey(entry.key),
            entry.key,
            entry.originalValue,
          ),
        );
      }
      if (rollback.oldVerifierSalt == null) {
        await delete(_passwordVerifierSaltKey);
      } else {
        await writePlain(_passwordVerifierSaltKey, rollback.oldVerifierSalt!);
      }
      if (rollback.oldVerifier == null) {
        await delete(_passwordVerifierKey);
      } else {
        await writePlain(_passwordVerifierKey, rollback.oldVerifier!);
      }
      if (isAuthenticationGenerationCurrent(generation)) {
        setSessionPassword(currentPassword);
      }
      await _deleteRotationRecordBestEffort();
    } catch (rollbackError, rollbackStackTrace) {
      await _markRollbackFailedBestEffort();
      debugPrint(
        'AppSecureStore: rollback failed: $rollbackError\n$rollbackStackTrace',
      );
    }
  }

  FlutterSecureStorage _encryptedSecretStorageForKey(String key) {
    return key.startsWith(_accountMnemonicKeyPrefix)
        ? _mnemonicStorage
        : _storage;
  }

  bool _isAppManagedGeneralSecretKey(String key) {
    return key.startsWith(_votingHotkeyKeyPrefix) ||
        key == kPaymentLinkRecoveryStorageKey ||
        key == kPaymentLinkReceivedStorageKey ||
        key == kPendingAccountMnemonicStorageKey ||
        key.startsWith(kRetainedIosSetupPrefix);
  }

  Future<void> _deleteRotationRecordBestEffort() async {
    try {
      await delete(_passwordRotationInProgressKey);
    } catch (error, stackTrace) {
      debugPrint(
        'AppSecureStore: failed to delete rotation record: $error\n$stackTrace',
      );
    }
  }

  Future<void> _markRollbackFailedBestEffort() async {
    try {
      // If rollback cannot even replace the forward journal, do not let the
      // next boot silently roll forward after the UI reported failure.
      await writePlain(
        _passwordRotationInProgressKey,
        jsonEncode({'v': 1, 'kind': _passwordRotationRollbackFailedKind}),
      );
    } catch (error, stackTrace) {
      debugPrint(
        'AppSecureStore: failed to mark rollback failure: $error\n$stackTrace',
      );
    }
  }

  Future<String> _getOrCreateSaltBase64({int? generation}) async {
    final encoded = await readPlain(_secureStoreSaltKey);
    if (generation != null) _checkSessionGeneration(generation);
    if (encoded != null && encoded.isNotEmpty) {
      return encoded;
    }

    final salt = _randomBytes(16);
    final generated = base64Encode(salt);
    await writePlain(_secureStoreSaltKey, generated);
    if (generation != null) _checkSessionGeneration(generation);
    return generated;
  }

  List<int> _randomBytes(int length) {
    final random = Random.secure();
    return List<int>.generate(length, (_) => random.nextInt(256));
  }

  String _randomHex(int bytes) {
    final data = _randomBytes(bytes);
    final buffer = StringBuffer();
    for (final byte in data) {
      buffer.write(byte.toRadixString(16).padLeft(2, '0'));
    }
    return buffer.toString();
  }
}

bool get _usesSeparateMacOsMnemonicStorage =>
    !kIsWeb && defaultTargetPlatform == TargetPlatform.macOS;

bool _isAccountMnemonicKey(String key) =>
    key.startsWith(_accountMnemonicKeyPrefix);

String _accountMnemonicKey(String accountUuid) =>
    '$_accountMnemonicKeyPrefix$accountUuid';

String _mnemonicSecureStoreServiceForNetwork(String networkName) {
  return '${secureStoreServiceForNetwork(networkName)}.mnemonic';
}

class _AccountMnemonicMigrationResult {
  const _AccountMnemonicMigrationResult({
    required this.mnemonicsAvailable,
    required this.legacyCleanupComplete,
  });

  static const complete = _AccountMnemonicMigrationResult(
    mnemonicsAvailable: true,
    legacyCleanupComplete: true,
  );

  final bool mnemonicsAvailable;
  final bool legacyCleanupComplete;
}

class _AsyncLock {
  Future<void> _tail = Future<void>.value();
  int _pendingCount = 0;

  Future<void>? get pendingCompletion => _pendingCount == 0 ? null : _tail;

  Future<T> run<T>(Future<T> Function() action) {
    final previous = _tail;
    final completer = Completer<void>();
    _tail = completer.future;
    _pendingCount++;

    return previous.then((_) => Future<T>.sync(action)).whenComplete(() {
      _pendingCount--;
      completer.complete();
    });
  }
}

class _PasswordRotationEntry {
  const _PasswordRotationEntry({required this.key, required this.rotatedValue});

  final String key;
  final String rotatedValue;
}

class _PasswordRotationRollbackEntry {
  const _PasswordRotationRollbackEntry({
    required this.key,
    required this.originalValue,
  });

  final String key;
  final String originalValue;
}

class _PasswordRotationRollbackSnapshot {
  const _PasswordRotationRollbackSnapshot({
    required this.oldVerifierSalt,
    required this.oldVerifier,
    required this.entries,
  });

  final String? oldVerifierSalt;
  final String? oldVerifier;
  final List<_PasswordRotationRollbackEntry> entries;
}

class _PasswordRotationRecord {
  const _PasswordRotationRecord({
    required this.newVerifierSalt,
    required this.newVerifier,
    required this.entries,
  });

  final String newVerifierSalt;
  final String newVerifier;
  final List<_PasswordRotationEntry> entries;

  String serialize() {
    return jsonEncode({
      'v': 1,
      'newVerifierSalt': newVerifierSalt,
      'newVerifier': newVerifier,
      'entries': entries
          .map(
            (entry) => {'key': entry.key, 'rotatedValue': entry.rotatedValue},
          )
          .toList(),
    });
  }

  static _PasswordRotationRecord? tryParse(String raw) {
    try {
      final json = jsonDecode(raw);
      if (json is! Map<String, dynamic>) return null;
      if (json['v'] != 1) return null;

      final entriesJson = json['entries'];
      if (entriesJson is! List) return null;
      final newVerifierSalt = json['newVerifierSalt'];
      final newVerifier = json['newVerifier'];
      if (newVerifierSalt is! String || newVerifier is! String) return null;

      return _PasswordRotationRecord(
        newVerifierSalt: newVerifierSalt,
        newVerifier: newVerifier,
        entries: entriesJson.map((entry) {
          final entryJson = entry as Map<String, dynamic>;
          return _PasswordRotationEntry(
            key: entryJson['key'] as String,
            rotatedValue: entryJson['rotatedValue'] as String,
          );
        }).toList(),
      );
    } catch (_) {
      return null;
    }
  }
}

bool _isRollbackFailedRotationRecord(String raw) {
  try {
    final json = jsonDecode(raw);
    return json is Map<String, dynamic> &&
        json['v'] == 1 &&
        json['kind'] == _passwordRotationRollbackFailedKind;
  } catch (_) {
    return false;
  }
}

bool _isEncryptedPayload(String raw) {
  try {
    final json = jsonDecode(raw);
    if (json is! Map<String, dynamic>) return false;
    if (json['v'] != 1) return false;

    final nonce = json['n'];
    final cipherText = json['c'];
    final mac = json['m'];
    if (nonce is! String || cipherText is! String || mac is! String) {
      return false;
    }

    base64Decode(nonce);
    base64Decode(cipherText);
    base64Decode(mac);
    return true;
  } catch (_) {
    return false;
  }
}
