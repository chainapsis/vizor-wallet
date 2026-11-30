import 'dart:convert';
import 'dart:io';

import '../../providers/account_models.dart';
import '../config/network_config.dart';
import '../security/software_wallet_secret.dart';
import 'app_secure_store.dart';

const _journalKey = 'zcash_ios_keychain_recovery_v1';
const kIosRecoveryBiometricsDbNameKey = 'zcash_ios_recovery_biometrics_db';

class IosKeychainRecoveryAccount {
  const IosKeychainRecoveryAccount(this.account, this.zip32AccountIndex);

  final AccountInfo account;
  final int zip32AccountIndex;
}

Future<List<IosKeychainRecoveryAccount>> iosKeychainRecoveryAccounts(
  AppSecureStore store,
  List<AccountInfo> accounts,
) async {
  final candidates = <IosKeychainRecoveryAccount>[];
  for (final account in accounts) {
    if (account.isHardware) continue;
    // Older local creation used index zero and manual multi-account import
    // saved its indices. Older Wallet Link imports could lose a nonzero index.
    final index =
        account.zip32AccountIndex ??
        (account.walletLinkSourceAccountUuid == null ? 0 : null);
    if (index != null &&
        index >= 0 &&
        index < (1 << 31) &&
        await store.hasEncryptedAccountMnemonic(account.uuid)) {
      candidates.add(IosKeychainRecoveryAccount(account, index));
    }
  }
  candidates.sort((a, b) => a.account.order.compareTo(b.account.order));
  return candidates;
}

/// A container-local marker distinguishes a first account setup interrupted
/// on this installation from a setup journal retained after uninstall.
File iosWalletInstallMarker(Directory directory) => File(
  '${directory.path}${Platform.pathSeparator}.vizor_install_${kZcashDefaultNetworkName}_v1',
);

/// File.exists() also returns false on some filesystem errors. Only an
/// inspectable directory without this entry establishes that the DB is gone.
Future<bool> isIosWalletDbAbsent(String dbPath) async {
  final file = File(dbPath);
  return !await file.parent
      .list(followLinks: false)
      .any((entry) => entry.path == dbPath);
}

/// Check for a lost DB pointer or an interrupted database write before
/// removing the Keychain data. Automatic cleanup checks for any wallet file.
/// An explicit discard can already have selected a specific wallet to remove.
Future<void> requireIosWalletFilesAbsentForReset(
  Directory directory,
  String dbName, {
  required bool requireReinstall,
  bool allowOtherWalletFiles = false,
}) async {
  if (!dbName.endsWith('.db') || dbName.contains(Platform.pathSeparator)) {
    throw StateError('Invalid iOS wallet database name.');
  }
  final dbPath = '${directory.path}${Platform.pathSeparator}$dbName';
  final installMarkerPath = iosWalletInstallMarker(directory).path;
  final walletDbFile = RegExp(r'^zcash_wallet_.*\.db(-wal|-shm|-journal)?$');
  final hasWalletFiles = await directory.list(followLinks: false).any((entry) {
    final path = entry.path;
    return (requireReinstall && path == installMarkerPath) ||
        path == dbPath ||
        path == '$dbPath-wal' ||
        path == '$dbPath-shm' ||
        path == '$dbPath-journal' ||
        (!allowOtherWalletFiles &&
            walletDbFile.hasMatch(path.split(Platform.pathSeparator).last));
  });
  if (hasWalletFiles) {
    throw StateError('Cannot confirm the iOS wallet was removed.');
  }
}

/// A private DB is rebuilt under a new name. An interrupted build can be
/// discarded. A commit journal is written only once the new DB and every
/// encrypted mnemonic are durable. Its publication can then be replayed even
/// on a locked launch.
class IosKeychainRecoveryJournal {
  IosKeychainRecoveryJournal._(
    this.dbName,
    this.accounts,
    this.activeUuid,
    this.sourceUuids,
    this.passwordRotation,
  );

  IosKeychainRecoveryJournal.staging(AppSecureStore store)
    : this._(store.newWalletDbName(), null, null, const [], null);

  final String dbName;
  final List<AccountInfo>? accounts;
  final String? activeUuid;
  final List<String> sourceUuids;
  final String? passwordRotation;

  String dbPath(Directory directory) =>
      '${directory.path}${Platform.pathSeparator}$dbName';

  static Future<IosKeychainRecoveryJournal?> read(AppSecureStore store) async {
    final raw = await store.readPlain(_journalKey);
    if (raw == null) return null;
    final record = jsonDecode(raw) as Map<String, dynamic>;
    final dbName = record['dbName'] as String;
    if (!RegExp(r'^zcash_wallet_[a-f0-9]{24}\.db$').hasMatch(dbName)) {
      throw StateError('Invalid recovery database name.');
    }
    final accounts = (record['accounts'] as List?)
        ?.map((entry) => AccountInfo.fromJson(entry as Map<String, dynamic>))
        .toList();
    final activeUuid = record['activeUuid'] as String?;
    final sourceUuids =
        (record['sourceUuids'] as List?)?.cast<String>() ?? const [];
    if (accounts != null &&
        (accounts.isEmpty ||
            !accounts.any((account) => account.uuid == activeUuid))) {
      throw StateError('Invalid recovered account selection.');
    }
    return IosKeychainRecoveryJournal._(
      dbName,
      accounts,
      activeUuid,
      sourceUuids,
      record['passwordRotation'] as String?,
    );
  }

  Future<void> write(AppSecureStore store) => store.writePlain(
    _journalKey,
    jsonEncode({
      'dbName': dbName,
      if (accounts != null)
        'accounts': accounts!.map((account) => account.toJson()).toList(),
      if (activeUuid != null) 'activeUuid': activeUuid,
      if (sourceUuids.isNotEmpty) 'sourceUuids': sourceUuids,
      if (passwordRotation != null) 'passwordRotation': passwordRotation,
    }),
  );

  IosKeychainRecoveryJournal ready(
    List<AccountInfo> recoveredAccounts,
    String selectedUuid, {
    required List<String> sourceUuids,
    String? passwordRotation,
  }) => IosKeychainRecoveryJournal._(
    dbName,
    recoveredAccounts,
    selectedUuid,
    sourceUuids,
    passwordRotation,
  );

  Future<void> publish(AppSecureStore store) async {
    final recoveredAccounts = accounts;
    if (recoveredAccounts == null) return;
    if (passwordRotation case final rotation?) {
      await store.applyIosRecoveryPasswordRotation(rotation);
      await store.writePlain(kIosRecoveryBiometricsDbNameKey, dbName);
    }
    await store.writePlain(
      kWalletAccountsKey,
      jsonEncode(recoveredAccounts.map((account) => account.toJson()).toList()),
    );
    await store.writePlain(kWalletActiveAccountKey, activeUuid!);
    // An unfinished setup can contain a secret not present in the account
    // list. Keep its ciphertext, but stop normal unlock from applying a
    // journal that belongs to the previous wallet database.
    final pending = await store.readPlain(kPendingAccountMnemonicStorageKey);
    if (pending != null) {
      await store.writePlain('$kRetainedIosSetupPrefix$dbName', pending);
      await store.delete(kPendingAccountMnemonicStorageKey);
    }
    await store.delete(kGiftWalletSetupStartedStorageKey);
    await store.writePlain(kWalletDbNameKey, dbName);
    final newUuids = recoveredAccounts.map((account) => account.uuid).toSet();
    for (final uuid in sourceUuids) {
      if (!newUuids.contains(uuid)) await store.deleteAccountMnemonic(uuid);
    }
    await store.delete(_journalKey);
  }
}

/// Read all candidate secrets before creating any replacement account.
Future<
  List<({IosKeychainRecoveryAccount candidate, SoftwareWalletSecret secret})>
>
readIosKeychainRecoverySecrets(
  AppSecureStore store,
  List<IosKeychainRecoveryAccount> candidates,
) async {
  final secrets =
      <({IosKeychainRecoveryAccount candidate, SoftwareWalletSecret secret})>[];
  for (final candidate in candidates) {
    final secret = await store.readAccountSoftwareWalletSecret(
      candidate.account.uuid,
      requireUnlockedSession: true,
    );
    if (secret == null) {
      throw StateError('A retained account is missing its recovery secret.');
    }
    secrets.add((candidate: candidate, secret: secret));
  }
  return secrets;
}
