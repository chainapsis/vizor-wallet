import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart' show kDebugMode, visibleForTesting;
import 'package:flutter/material.dart' show ThemeMode;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../main.dart' show log;
import 'core/profile_pictures.dart';
import 'core/config/app_version_config.dart';
import 'core/config/rpc_endpoint_config.dart';
import 'core/config/swap_remote_enable_config.dart';
import 'core/config/zcash_explorer.dart';
import 'core/l10n/app_language.dart';
import 'core/navigation/app_route_predicates.dart';
import 'core/storage/app_secure_store.dart';
import 'core/storage/ios_keychain_wallet_recovery.dart';
import 'core/storage/privacy_mode_persistence.dart';
import 'core/storage/enhance_pir_preference_store.dart';
import 'core/storage/wallet_paths.dart';
import 'core/storage/wallet_balance_cache.dart';
import 'core/storage/secure_storage_diagnostics.dart';
import 'providers/account_models.dart';
import 'providers/network_privacy_provider.dart';
import 'rust/api/sync.dart' as rust_sync;
import 'rust/api/wallet.dart' as rust_wallet;
import 'services/biometric_unlock.dart';

// Mirrors kBiometricUnlockEnabledKey in providers/biometric_unlock_provider.dart;
// kept local to avoid a bootstrap → provider import cycle.
const _biometricUnlockEnabledKey = 'zcash_biometric_unlock_enabled';
const _e2eLightwalletdUrlOverride = String.fromEnvironment(
  'ZCASH_E2E_LIGHTWALLETD_URL',
);

final appBootstrapProvider = Provider<AppBootstrapState>((_) {
  throw StateError('appBootstrapProvider must be overridden in main()');
});

typedef AppBootstrapRetry = Future<void> Function();

final appBootstrapRetryProvider = Provider<AppBootstrapRetry>((_) {
  return () async {};
});

enum AppBootstrapFailureKind {
  secureStorageUnavailable,
  startupFailure,
  walletDbMigrationFailed,
}

class AppBootstrapState {
  const AppBootstrapState({
    required this.initialLocation,
    required this.initialAccountState,
    required this.initialSyncSnapshot,
    required this.network,
    required this.rpcEndpointConfig,
    this.explorerUrlTemplate = '',
    required this.themeMode,
    this.appLanguage = AppLanguage.en,
    required this.privacyModeEnabled,
    required this.isPasswordConfigured,
    required this.isUnlocked,
    required this.passwordRotationRecoveryFailed,
    this.swapEnabledOverrideCachedForRelease = false,
    this.biometricUnlockEnabled = false,
    this.syncKeepAwakeEnabled = false,
    this.syncKeepAwakePromptSeen = false,
    this.flipToHideBalanceEnabled = false,
    this.hideBalanceOnUnlockEnabled = false,
    this.enhancePirEnabled = false,
    this.nearSwapPrivacyEnabled = false,
    this.iosKeychainRecoveryPending = false,
    this.iosRecoveryBiometricsPending = false,
    this.failureKind,
    this.failureMessage,
  });

  final String initialLocation;
  final AccountState initialAccountState;
  final AppSyncSnapshot initialSyncSnapshot;
  final String network;
  final RpcEndpointConfig rpcEndpointConfig;
  final String explorerUrlTemplate;
  final ThemeMode themeMode;

  /// The saved language; English when nothing is saved or it cannot be read.
  final AppLanguage appLanguage;
  final bool privacyModeEnabled;
  final bool hideBalanceOnUnlockEnabled;
  final bool swapEnabledOverrideCachedForRelease;
  final bool syncKeepAwakeEnabled;
  final bool syncKeepAwakePromptSeen;

  /// Whether turning the phone screen-down hides amounts (mobile). Off unless
  /// turned on in Settings.
  final bool flipToHideBalanceEnabled;

  /// The saved private queries setting, or `null` when it could not be read.
  /// An unreadable setting is private for this launch, but unconfirmed: see
  /// [readEnhancePirEnabledPreference].
  final bool? enhancePirEnabled;

  /// The saved NEAR swap privacy setting, or `null` when it could not be read
  /// (see `NearSwapPrivacyNotifier`).
  final bool? nearSwapPrivacyEnabled;

  /// Whether biometric unlock was enabled at startup, read synchronously from
  /// secure storage. The unlock screen uses this to paint the biometric
  /// backdrop on the first frame before the async availability probe resolves.
  final bool biometricUnlockEnabled;
  final bool isPasswordConfigured;
  final bool isUnlocked;
  final bool passwordRotationRecoveryFailed;
  final bool iosKeychainRecoveryPending;
  final bool iosRecoveryBiometricsPending;
  final AppBootstrapFailureKind? failureKind;
  final String? failureMessage;

  bool get hasWallet => initialAccountState.hasAccounts;
  bool get requiresUnlock => hasWallet && !isUnlocked;
  bool get hasBlockingFailure => failureKind != null;

  static final empty = AppBootstrapState(
    initialLocation: '/welcome',
    initialAccountState: AccountState(),
    initialSyncSnapshot: AppSyncSnapshot.empty,
    network: kZcashDefaultNetworkName,
    rpcEndpointConfig: defaultRpcEndpointConfig(kZcashDefaultNetworkName),
    themeMode: ThemeMode.system,
    privacyModeEnabled: false,
    isPasswordConfigured: false,
    isUnlocked: false,
    passwordRotationRecoveryFailed: false,
  );

  static AppBootstrapState blocked({
    required AppBootstrapFailureKind failureKind,
    required String failureMessage,
  }) => AppBootstrapState(
    initialLocation: '/storage-unavailable',
    initialAccountState: AccountState(),
    initialSyncSnapshot: AppSyncSnapshot.empty,
    network: kZcashDefaultNetworkName,
    rpcEndpointConfig: defaultRpcEndpointConfig(kZcashDefaultNetworkName),
    themeMode: ThemeMode.system,
    privacyModeEnabled: false,
    isPasswordConfigured: false,
    isUnlocked: false,
    passwordRotationRecoveryFailed: false,
    failureKind: failureKind,
    failureMessage: failureMessage,
  );
}

class AppSyncSnapshot {
  const AppSyncSnapshot({
    this.accountUuid,
    this.hasAccountScopedData = false,
    this.cachedBalance,
    required this.scannedHeight,
    required this.chainTipHeight,
    required this.percentage,
    this.syncJobId = '',
    this.startedFromCompletedSync = false,
    this.isSyncComplete = false,
    required this.transparentBalance,
    required this.saplingBalance,
    required this.orchardBalance,
    required this.ironwoodBalance,
    required this.orchardLockedBalance,
    required this.transparentPendingBalance,
    this.transparentLockedBalance,
    this.transparentAuthority = rust_sync.TransparentBalanceAuthority.current,
    this.transparentLastKnownBalance,
    this.transparentStop,
    this.transparentPrivate = false,
    required this.saplingPendingBalance,
    required this.orchardPendingBalance,
    required this.ironwoodPendingBalance,
    required this.canShieldTransparentBalance,
    required this.shieldTransparentFee,
    required this.shieldTransparentAmount,
    required this.spendableBalance,
    required this.totalBalance,
    required this.recentTransactions,
  });

  final String? accountUuid;
  final bool hasAccountScopedData;
  final CachedWalletBalance? cachedBalance;
  final int scannedHeight;
  final int chainTipHeight;
  final double percentage;

  /// Unfinished Rust sync job [percentage] belongs to, or empty when
  /// [percentage] is the scanned share of blocks.
  final String syncJobId;

  /// Whether [syncJobId] started from a completed sync: a catch-up the last
  /// session left, which the next sync continues as one.
  final bool startedFromCompletedSync;
  final bool isSyncComplete;
  final BigInt transparentBalance;
  final BigInt saplingBalance;
  final BigInt orchardBalance;
  final BigInt ironwoodBalance;
  final BigInt orchardLockedBalance;
  final BigInt transparentPendingBalance;

  /// See `SyncState.transparentLockedBalance`; `null` is none.
  final BigInt? transparentLockedBalance;

  /// See `SyncState.transparentAuthority`.
  final rust_sync.TransparentBalanceAuthority transparentAuthority;
  final BigInt? transparentLastKnownBalance;

  /// See `SyncState.transparentStop`.
  final rust_sync.TransparentStopReason? transparentStop;

  /// See `SyncState.transparentPrivate`.
  final bool transparentPrivate;
  final BigInt saplingPendingBalance;
  final BigInt orchardPendingBalance;
  final BigInt ironwoodPendingBalance;
  final bool canShieldTransparentBalance;
  final BigInt shieldTransparentFee;
  final BigInt shieldTransparentAmount;
  final BigInt spendableBalance;
  final BigInt totalBalance;
  final List<rust_sync.TransactionInfo> recentTransactions;

  static final empty = AppSyncSnapshot(
    scannedHeight: 0,
    chainTipHeight: 0,
    percentage: 0,
    transparentBalance: BigInt.zero,
    saplingBalance: BigInt.zero,
    orchardBalance: BigInt.zero,
    ironwoodBalance: BigInt.zero,
    orchardLockedBalance: BigInt.zero,
    transparentPendingBalance: BigInt.zero,
    saplingPendingBalance: BigInt.zero,
    orchardPendingBalance: BigInt.zero,
    ironwoodPendingBalance: BigInt.zero,
    canShieldTransparentBalance: false,
    shieldTransparentFee: BigInt.zero,
    shieldTransparentAmount: BigInt.zero,
    spendableBalance: BigInt.zero,
    totalBalance: BigInt.zero,
    recentTransactions: [],
  );

  static AppSyncSnapshot emptyForAccount(String accountUuid) => AppSyncSnapshot(
    accountUuid: accountUuid,
    scannedHeight: 0,
    chainTipHeight: 0,
    percentage: 0,
    transparentBalance: BigInt.zero,
    saplingBalance: BigInt.zero,
    orchardBalance: BigInt.zero,
    ironwoodBalance: BigInt.zero,
    orchardLockedBalance: BigInt.zero,
    transparentPendingBalance: BigInt.zero,
    saplingPendingBalance: BigInt.zero,
    orchardPendingBalance: BigInt.zero,
    ironwoodPendingBalance: BigInt.zero,
    canShieldTransparentBalance: false,
    shieldTransparentFee: BigInt.zero,
    shieldTransparentAmount: BigInt.zero,
    spendableBalance: BigInt.zero,
    totalBalance: BigInt.zero,
    recentTransactions: [],
  );
}

Future<AppBootstrapState> loadAppBootstrap({
  AppSecureStore? secureStore,
  @visibleForTesting bool? detectIosKeychainRecovery,
}) async {
  final storage = secureStore ?? AppSecureStore.instance;
  final checkIosRecovery = detectIosKeychainRecovery ?? Platform.isIOS;

  try {
    log('bootstrap: loading startup snapshot');
    await SecureStorageDiagnostics.instance.bootstrap(
      StorageBootstrapStage.started,
    );
    await ensureIosSecureStoreAccessibilityMigrated();
    await storage.encodeLegacyLinuxKeyringValues();
    final directory = await getWalletSupportDirectory();
    if (checkIosRecovery) {
      final pendingReset = await storage.pendingIosWalletReset();
      if (pendingReset != null) {
        await _resetIosWallet(
          storage,
          directory,
          pendingReset.dbName,
          startFresh: pendingReset.startFresh,
        );
      }
      final journal = await IosKeychainRecoveryJournal.read(storage);
      if (journal?.passwordRotation != null) storage.clearSessionPassword();
      await journal?.publish(storage);
    }
    final dbName = await storage.ensureWalletDbName();
    await _applyE2eBootstrapOverrides(storage);
    var passwordRotationRecoveryFailed = false;
    try {
      await storage.recoverInterruptedPasswordRotation();
    } on PasswordRotationRecoveryFailedException catch (e) {
      // Fail open so the user can still try either password, but keep the
      // sticky journal visible to the UI instead of silently clearing it.
      passwordRotationRecoveryFailed = true;
      log('bootstrap: unsafe password rotation recovery state: $e');
    } on SecureStorageUnavailableException {
      rethrow;
    } catch (e) {
      log('bootstrap: failed to recover password rotation: $e');
    }
    var network = resolveStoredOrDefaultZcashNetworkName(
      await storage.readString(kWalletNetworkKey),
    );
    var rpcEndpointConfig = await _readRpcEndpointConfig(storage, network);
    final explorerUrlTemplate = await _readExplorerUrlTemplate(storage);
    final themeMode = await _readThemeMode(storage);
    final appLanguage = await _readAppLanguage(storage);
    final privacyModeEnabled = await PrivacyModePersistence(
      storage,
    ).readAndRecover();
    final hideBalanceOnUnlockEnabled = await _readPlainBool(
      storage,
      key: kHideBalanceOnUnlockKey,
      label: 'hide balance on unlock flag', // l10n-ignore: log label
    );
    final swapEnabledOverrideCachedForRelease =
        await _readSwapEnabledOverrideCachedForRelease();
    var biometricUnlockEnabled = await _readBiometricUnlockEnabled(storage);
    final syncKeepAwakeEnabled = await _readPlainBool(
      storage,
      key: kSyncKeepAwakeEnabledKey,
      label: 'sync keep-awake enabled flag', // l10n-ignore: log label
    );
    final syncKeepAwakePromptSeen = await _readPlainBool(
      storage,
      key: kSyncKeepAwakePromptSeenKey,
      label: 'sync keep-awake prompt seen flag', // l10n-ignore: log label
    );
    final flipToHideBalanceEnabled = await _readPlainBool(
      storage,
      key: kFlipToHideBalanceEnabledKey,
      label: 'flip to hide enabled flag', // l10n-ignore: log label
    );
    final enhancePirEnabled = await readEnhancePirEnabledPreference(storage);
    final nearSwapPrivacyEnabled = await readNearSwapPrivacyPreference();
    var isPasswordConfigured = await storage.isPasswordConfigured();
    var isUnlocked = storage.hasSessionPassword;
    final installMarker = checkIosRecovery
        ? iosWalletInstallMarker(directory)
        : null;
    final dbPath = '${directory.path}${Platform.pathSeparator}$dbName';
    final databaseExists = rust_wallet.walletExists(dbPath: dbPath);
    if (databaseExists) {
      try {
        log('bootstrap: ensuring wallet DB migrations before startup snapshot');
        await rust_wallet.ensureWalletDbMigrated(
          dbPath: dbPath,
          network: network,
        );
      } catch (e) {
        log('bootstrap: wallet DB migration preflight failed: $e');
        await SecureStorageDiagnostics.instance.bootstrap(
          StorageBootstrapStage.blocked,
        );
        return AppBootstrapState.blocked(
          failureKind: AppBootstrapFailureKind.walletDbMigrationFailed,
          failureMessage: _walletDbMigrationFailureMessage(e),
        );
      }
    }
    final storedAccounts = await _readStoredAccounts(storage);
    // Only presence is needed while locked; never decrypt the setup journal
    // before the user unlocks an account that was actually created.
    final hasPendingGiftMnemonic =
        await storage.readPlain(kPendingAccountMnemonicStorageKey) != null;
    final hasStartedGiftSetup =
        await storage.readPlain(kGiftWalletSetupStartedStorageKey) != null;
    // Import prepares the ordinary password rather than the Gift creation
    // marker. Its handoff must also keep an interrupted walletless setup from
    // skipping passcode setup after restart. Leave the bearer journal for import
    // recovery; only credentials without a durable account are discarded.
    final hasPendingGiftImport =
        await storage.readPlain(kGiftClaimImportHandoffStorageKey) != null;
    final hasPendingGiftSetup =
        hasStartedGiftSetup || hasPendingGiftMnemonic || hasPendingGiftImport;
    final storedAccountsByUuid = {
      for (final account in storedAccounts) account.uuid: account,
    };
    final storedActiveUuid = await storage.readString(kWalletActiveAccountKey);
    await SecureStorageDiagnostics.instance.bootstrap(
      StorageBootstrapStage.metadata,
      passwordConfigured: isPasswordConfigured,
      databaseExists: databaseExists,
      storedAccountCount: storedAccounts.length,
    );

    var rustAccounts = <AccountInfo>[];
    if (databaseExists) {
      try {
        final legacyHardwareAccounts = legacyHardwareAccountsForBackfill(
          storedAccounts,
        );
        if (legacyHardwareAccounts.isNotEmpty) {
          try {
            await rust_wallet.backfillLegacyHardwareAccounts(
              dbPath: dbPath,
              network: network,
              accounts: legacyHardwareAccounts,
            );
          } catch (e) {
            log('bootstrap: failed to backfill legacy hardware accounts: $e');
          }
        }
        final listed = await rust_wallet.listAccounts(
          dbPath: dbPath,
          network: network,
        );
        rustAccounts = listed.indexed.map((entry) {
          final (index, account) = entry;
          final hardwareSignerKind = HardwareSignerKind.fromJson(
            account.hardwareSignerKind,
          );
          if (account.isHardware != (hardwareSignerKind != null)) {
            throw StateError(
              'Rust account ${account.uuid} returned inconsistent hardware signer metadata.',
            );
          }
          final stored = storedAccountsByUuid[account.uuid];
          return mergeBootstrappedAccountInfo(
            rustAccount: AccountInfo(
              uuid: account.uuid,
              name: account.name,
              order: index,
              isHardware: account.isHardware,
              hardwareSignerKind: hardwareSignerKind,
              birthdayHeight: account.birthdayHeight,
              zip32AccountIndex: account.zip32AccountIndex,
              isSeedAnchor: account.isSeedAnchor,
            ),
            storedAccount: stored,
            order: index,
          );
        }).toList();
        log('bootstrap: rust accounts=${rustAccounts.length}');
      } catch (e) {
        log('bootstrap: failed to list Rust accounts: $e');
        // An unreadable DB is not an empty DB. Preserve the setup records and
        // stop startup rather than discard credentials or reopen onboarding.
        if (hasPendingGiftSetup) rethrow;
      }
    }

    var iosKeychainRecoveryPending = false;
    var resetIosWallet = false;
    if (checkIosRecovery && !databaseExists) {
      if (!await isIosWalletDbAbsent(dbPath)) {
        throw StateError('The iOS wallet database could not be inspected.');
      }
      final hasInstallMarker = await installMarker!.exists();
      final retainedSetup =
          (hasPendingGiftMnemonic || hasPendingGiftImport) && !hasInstallMarker;
      if (storedAccounts.isNotEmpty ||
          retainedSetup ||
          (isPasswordConfigured && !hasPendingGiftSetup)) {
        final candidates = isPasswordConfigured
            ? await iosKeychainRecoveryAccounts(storage, storedAccounts)
            : const <IosKeychainRecoveryAccount>[];
        iosKeychainRecoveryPending = candidates.isNotEmpty;
        if (iosKeychainRecoveryPending) {
          storage.clearSessionPassword();
        } else if (passwordRotationRecoveryFailed) {
          throw const PasswordRotationRecoveryFailedException();
        } else if (hasInstallMarker && storedAccounts.isEmpty) {
          // A normal first-wallet setup can stop after preparing its
          // credential, before creating an account.
          await requireIosWalletFilesAbsentForReset(
            directory,
            dbName,
            requireReinstall: false,
          );
          await storage.clearPasswordConfiguration(
            requireNoAccountMnemonics: true,
          );
          isPasswordConfigured = false;
        } else {
          await _resetIosWallet(storage, directory, dbName);
          isPasswordConfigured = false;
          biometricUnlockEnabled = false;
          resetIosWallet = true;
          network = kZcashDefaultNetworkName;
          rpcEndpointConfig = defaultRpcEndpointConfig(network);
        }
        isUnlocked = false;
      }
    }
    final accounts = checkIosRecovery && !databaseExists
        ? const <AccountInfo>[]
        : rustAccounts.isNotEmpty
        ? rustAccounts
        : storedAccounts;
    if (checkIosRecovery && databaseExists && rustAccounts.isNotEmpty) {
      final indices = {
        for (final account in rustAccounts)
          account.uuid: account.zip32AccountIndex,
      };
      bool needsIndex(AccountInfo account) =>
          !account.isHardware &&
          account.zip32AccountIndex == null &&
          indices[account.uuid] != null;
      if (storedAccounts.any(needsIndex)) {
        // Backfill only the persisted records. In-flight accounts may be in the
        // DB before their mnemonic or persona has reached Keychain.
        final updated = [
          for (final account in storedAccounts)
            if (needsIndex(account))
              account.copyWith(zip32AccountIndex: indices[account.uuid])
            else
              account,
        ];
        await storage.writePlain(
          kWalletAccountsKey,
          jsonEncode(updated.map((account) => account.toJson()).toList()),
        );
      }
    }
    if (!iosKeychainRecoveryPending &&
        !resetIosWallet &&
        hasPendingGiftSetup &&
        accounts.isEmpty) {
      if (!databaseExists) {
        // walletExists uses a filesystem existence check, which can also be
        // false when the file cannot be inspected. Confirm its absence before
        // removing the password that would protect a created account.
        final dbFile = File(dbPath);
        final dbIsPresent = await dbFile.parent
            .list(followLinks: false)
            .any((entry) => entry.path == dbPath);
        if (dbIsPresent) {
          throw StateError(
            'The pending Gift wallet DB could not be inspected.',
          );
        }
      }
      // No account was created. Leave a setup record until credential deletes
      // finish so another interruption can repeat cleanup on the next launch.
      await storage.clearPasswordConfiguration();
      isPasswordConfigured = await storage.isPasswordConfigured();
      isUnlocked = storage.hasSessionPassword;
      log('bootstrap: discarded Gift setup before account creation');
    } else if (hasStartedGiftSetup &&
        !hasPendingGiftMnemonic &&
        accounts.isNotEmpty) {
      // The account is durable and journal cleanup already finished. Removing
      // the remaining plain marker must not alter its password or account data.
      try {
        await storage.delete(kGiftWalletSetupStartedStorageKey);
      } catch (error) {
        // This marker contains no recovery material. Keep the usable account
        // available and retry marker cleanup on a later launch.
        log('bootstrap: completed Gift setup marker cleanup failed: $error');
      }
    }
    if (installMarker != null &&
        !iosKeychainRecoveryPending &&
        !await installMarker.exists()) {
      await installMarker.writeAsString('', flush: true);
    }
    final activeAccountUuid = _resolveActiveUuid(storedActiveUuid, accounts);
    String? activeAddress;
    if (isUnlocked && activeAccountUuid != null) {
      try {
        activeAddress = await rust_wallet.getUnifiedAddress(
          dbPath: dbPath,
          network: network,
          accountUuid: activeAccountUuid,
        );
      } catch (error) {
        log('bootstrap: active address unavailable: $error');
      }
    }
    final hasWallet = accounts.isNotEmpty;
    final iosRecoveryBiometricsPending =
        checkIosRecovery &&
        databaseExists &&
        hasWallet &&
        await storage.readPlain(kIosRecoveryBiometricsDbNameKey) == dbName;
    var initialSyncSnapshot = AppSyncSnapshot.empty;

    if (isUnlocked &&
        hasWallet &&
        activeAccountUuid != null &&
        rust_wallet.walletExists(dbPath: dbPath)) {
      initialSyncSnapshot = await _loadInitialSyncSnapshot(
        dbPath: dbPath,
        network: network,
        accountUuid: activeAccountUuid,
      );
    }

    final initialLocation = iosKeychainRecoveryPending
        ? kIosPreviousWalletPath
        : !hasWallet
        ? '/welcome'
        : !isUnlocked
        ? '/unlock'
        : iosRecoveryBiometricsPending
        ? kMobileBiometricsPath
        : '/home';
    await SecureStorageDiagnostics.instance.bootstrap(
      StorageBootstrapStage.ready,
      passwordConfigured: isPasswordConfigured,
      storedAccountCount: accounts.length,
    );

    log(
      'bootstrap: hasWallet=$hasWallet, passwordConfigured=$isPasswordConfigured, '
      'unlocked=$isUnlocked, initialLocation=$initialLocation',
    );

    return AppBootstrapState(
      initialLocation: initialLocation,
      initialAccountState: AccountState(
        accounts: accounts,
        activeAccountUuid: activeAccountUuid,
        activeAddress: activeAddress,
      ),
      initialSyncSnapshot: initialSyncSnapshot,
      network: network,
      rpcEndpointConfig: rpcEndpointConfig,
      explorerUrlTemplate: explorerUrlTemplate,
      themeMode: themeMode,
      appLanguage: appLanguage,
      privacyModeEnabled: privacyModeEnabled,
      hideBalanceOnUnlockEnabled: hideBalanceOnUnlockEnabled,
      swapEnabledOverrideCachedForRelease: swapEnabledOverrideCachedForRelease,
      biometricUnlockEnabled:
          !iosKeychainRecoveryPending && biometricUnlockEnabled,
      iosKeychainRecoveryPending: iosKeychainRecoveryPending,
      iosRecoveryBiometricsPending: iosRecoveryBiometricsPending,
      syncKeepAwakeEnabled: syncKeepAwakeEnabled,
      syncKeepAwakePromptSeen: syncKeepAwakePromptSeen,
      flipToHideBalanceEnabled: flipToHideBalanceEnabled,
      enhancePirEnabled: enhancePirEnabled,
      nearSwapPrivacyEnabled: nearSwapPrivacyEnabled,
      isPasswordConfigured: isPasswordConfigured,
      isUnlocked: isUnlocked,
      passwordRotationRecoveryFailed: passwordRotationRecoveryFailed,
    );
  } on SecureStorageUnavailableException catch (e) {
    await SecureStorageDiagnostics.instance.bootstrap(
      StorageBootstrapStage.blocked,
    );
    log('bootstrap: secure storage unavailable: $e');
    return AppBootstrapState.blocked(
      failureKind: AppBootstrapFailureKind.secureStorageUnavailable,
      failureMessage:
          'Vizor needs access to secure storage before it can open your wallet.', // l10n-ignore: diagnostic; the screen words it by failureKind
    );
  } catch (e) {
    log('bootstrap: failed, blocking startup: $e');
    await SecureStorageDiagnostics.instance.bootstrap(
      StorageBootstrapStage.blocked,
    );
    return AppBootstrapState.blocked(
      failureKind: AppBootstrapFailureKind.startupFailure,
      failureMessage:
          'Vizor could not load its startup state.', // l10n-ignore: diagnostic; the screen words it by failureKind
    );
  }
}

Future<void> _resetIosWallet(
  AppSecureStore storage,
  Directory directory,
  String dbName, {
  bool startFresh = false,
}) async {
  await requireIosWalletFilesAbsentForReset(
    directory,
    dbName,
    requireReinstall: !startFresh,
    allowOtherWalletFiles: startFresh,
  );
  final storedDbName = await storage.readPlain(kWalletDbNameKey);
  if (storedDbName != null && storedDbName != dbName) {
    throw StateError('The iOS wallet changed during reset.');
  }
  if (startFresh) {
    // The user already confirmed the discard. Finish its Keychain and Tor
    // cleanup before the app can open Welcome or resume the old route.
    await storage.resetRetainedIosWallet(
      dbName,
      clearNetworkPrivacy: resetNetworkPrivacyAfterWalletWipe,
    );
    return;
  }
  final hasBiometricCredential =
      Platform.isIOS && await _readBiometricUnlockEnabled(storage);
  await storage.resetUnrecoverableIosWallet(
    dbName,
    clearBiometricCredential: hasBiometricCredential
        ? BiometricUnlock().disable
        : null,
  );
}

@visibleForTesting
List<rust_wallet.LegacyHardwareAccount> legacyHardwareAccountsForBackfill(
  Iterable<AccountInfo> accounts,
) => accounts
    .where((account) => account.isHardware)
    .map(
      (account) => rust_wallet.LegacyHardwareAccount(
        accountUuid: account.uuid,
        hardwareSignerKind: account.hardwareSignerKind!.name,
      ),
    )
    .toList(growable: false);

String _walletDbMigrationFailureMessage(Object error) {
  final message = error.toString().toLowerCase();
  if (message.contains('seedrequired') ||
      message.contains('seed is required') ||
      message.contains('wallet seed is required')) {
    return 'This wallet requires a database update that cannot be completed automatically.'; // l10n-ignore: diagnostic; the screen words it by failureKind
  }
  if (message.contains('seednotrelevant') ||
      message.contains('seed is not relevant') ||
      message.contains('not relevant to any derived accounts')) {
    return 'The available wallet seed does not match the database update requirement.'; // l10n-ignore: diagnostic; the screen words it by failureKind
  }
  if (message.contains('sqlite') &&
      (message.contains('not supported') ||
          message.contains('database not supported'))) {
    return 'The local SQLite version cannot open this wallet database.'; // l10n-ignore: diagnostic; the screen words it by failureKind
  }
  return 'The wallet database update did not complete.'; // l10n-ignore: diagnostic; the screen words it by failureKind
}

Future<void> _applyE2eBootstrapOverrides(AppSecureStore storage) async {
  final lightwalletdUrl = _e2eLightwalletdUrlOverride.trim();
  if (lightwalletdUrl.isEmpty) return;

  if (!kDebugMode) {
    log('bootstrap: ignoring E2E overrides outside debug mode');
    return;
  }

  await storage.writePlain(kRpcEndpointUrlKey, lightwalletdUrl);
  await storage.writePlain(kRpcEndpointPresetKey, kCustomRpcEndpointPresetId);
  log(
    'bootstrap: applied E2E lightwalletd override '
    'lightwalletd=$lightwalletdUrl',
  );
}

@visibleForTesting
AccountInfo mergeBootstrappedAccountInfo({
  required AccountInfo rustAccount,
  required AccountInfo? storedAccount,
  required int order,
}) {
  // Rust is authoritative for account existence/address. Dart secure storage
  // owns UI metadata that Rust does not update, so preserve it across relaunch.
  return AccountInfo(
    uuid: rustAccount.uuid,
    name: storedAccount?.name ?? rustAccount.name,
    order: storedAccount?.order ?? order,
    isHardware: rustAccount.isHardware,
    hardwareSignerKind: rustAccount.hardwareSignerKind,
    birthdayHeight: rustAccount.birthdayHeight,
    zip32AccountIndex: rustAccount.zip32AccountIndex,
    isSeedAnchor: rustAccount.isSeedAnchor,
    profilePictureId: normalizeProfilePictureId(
      storedAccount?.profilePictureId ?? kDefaultProfilePictureId,
    ),
    walletLinkSourceAccountUuid: storedAccount?.walletLinkSourceAccountUuid,
    ledgerLastTransport: storedAccount?.ledgerLastTransport,
    ledgerDeviceId: storedAccount?.ledgerDeviceId,
    ledgerDeviceName: storedAccount?.ledgerDeviceName,
    ledgerDeviceModel: storedAccount?.ledgerDeviceModel,
    setupPending: storedAccount?.setupPending ?? false,
    giftEducationPending: storedAccount?.giftEducationPending ?? false,
    backupReminderSnoozedUntilUtc: storedAccount?.backupReminderSnoozedUntilUtc,
    backupReminderSnoozeCount: storedAccount?.backupReminderSnoozeCount ?? 0,
  );
}

Future<RpcEndpointConfig> _readRpcEndpointConfig(
  AppSecureStore storage,
  String network,
) async {
  try {
    final storedUrl = await storage.readString(kRpcEndpointUrlKey);
    final storedPreset = await storage.readString(kRpcEndpointPresetKey);
    return resolveStoredRpcEndpointConfig(
      networkName: zcashNetworkFromName(network).name,
      storedUrl: storedUrl,
      storedPresetId: storedPreset,
    );
  } on SecureStorageUnavailableException {
    rethrow;
  } catch (e) {
    log('bootstrap: failed to read RPC endpoint: $e');
    return defaultRpcEndpointConfig(network);
  }
}

Future<String> _readExplorerUrlTemplate(AppSecureStore storage) async {
  try {
    final stored = await storage.readString(kZcashExplorerUrlKey);
    if (stored == null || stored.trim().isEmpty) return '';
    return normalizeExplorerUrlTemplate(stored);
  } on SecureStorageUnavailableException {
    rethrow;
  } on FormatException catch (e) {
    log('bootstrap: ignoring invalid explorer URL: $e');
    return '';
  } catch (e) {
    log('bootstrap: failed to read explorer URL: $e');
    return '';
  }
}

Future<ThemeMode> _readThemeMode(AppSecureStore storage) async {
  try {
    return _decodeThemeMode(await storage.readString(kThemeModeKey));
  } on SecureStorageUnavailableException {
    rethrow;
  } catch (e) {
    log('bootstrap: failed to read theme mode: $e');
    return ThemeMode.system;
  }
}

Future<AppLanguage> _readAppLanguage(AppSecureStore storage) async {
  try {
    return decodeAppLanguagePreference(
      await storage.readString(kAppLanguageKey),
    );
  } on SecureStorageUnavailableException {
    rethrow;
  } catch (e) {
    log('bootstrap: failed to read app language: $e');
    return AppLanguage.en;
  }
}

ThemeMode _decodeThemeMode(String? raw) {
  return switch (raw) {
    'light' => ThemeMode.light,
    'dark' => ThemeMode.dark,
    _ => ThemeMode.system,
  };
}

Future<bool> _readBiometricUnlockEnabled(AppSecureStore storage) async {
  // The enabled flag is written via writePlain (unencrypted), so it must be
  // read back via readPlain to match the biometric unlock provider's storage.
  return _readPlainBool(
    storage,
    key: _biometricUnlockEnabledKey,
    label: 'biometric unlock flag', // l10n-ignore: log label
  );
}

Future<bool> _readPlainBool(
  AppSecureStore storage, {
  required String key,
  required String label,
}) async {
  try {
    return (await storage.readPlain(key)) == 'true';
  } on SecureStorageUnavailableException {
    rethrow;
  } catch (e) {
    log('bootstrap: failed to read $label: $e');
    return false;
  }
}

/// Reads the install-scoped private queries preference.
///
/// The preference used to live in the secure-store plaintext lane, which a
/// wallet reset wipes wholesale. On the first launch after that move the saved
/// value is carried over into shared preferences and the legacy key is dropped,
/// so an upgrading install keeps the choice it already made.
///
/// A preference read must never block bootstrap, but an unreadable value is
/// unknown, not off. It returns `null`, which applies as private for this
/// launch only: nothing is written back, so the next launch that can read the
/// saved choice uses it. Resolving to off would release native background
/// work from its private default and send public lookups for a user who opted
/// in. An unknown value is never a confirmed choice, so it never durably
/// raises a wallet's transparent policy either.
@visibleForTesting
Future<bool?> readEnhancePirEnabledPreference(
  AppSecureStore storage, {
  EnhancePirPreferenceStore preferences =
      const SharedPreferencesEnhancePirStore(),
}) async {
  try {
    final saved = await preferences.readEnabled();
    if (saved != null) return saved;
  } catch (e) {
    log(
      'bootstrap: failed to read private queries preference; '
      'using private for this launch: $e',
    );
    return null;
  }
  var legacyEnabled = false;
  try {
    legacyEnabled =
        (await storage.readPlain(kLegacyEnhancePirEnabledKey)) == 'true';
  } catch (e) {
    // Leave the legacy key in place so a later launch can still migrate it.
    log(
      'bootstrap: failed to read legacy private queries flag; '
      'using private for this launch: $e',
    );
    return null;
  }
  try {
    await preferences.writeEnabled(legacyEnabled);
    await storage.delete(kLegacyEnhancePirEnabledKey);
  } catch (e) {
    // The value is still correct for this launch; the migration retries on the
    // next one, and any explicit toggle finishes it.
    log('bootstrap: failed to migrate private queries flag: $e');
  }
  return legacyEnabled;
}

Future<bool> _readSwapEnabledOverrideCachedForRelease() async {
  try {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getBool(swapEnabledOverrideStorageKey(kVizorReleaseVersion)) ??
        false;
  } catch (e) {
    log('bootstrap: failed to read swap override cache: $e');
    return false;
  }
}

Future<List<AccountInfo>> _readStoredAccounts(AppSecureStore storage) async {
  final accountsJson = await storage.readString(kWalletAccountsKey);
  if (accountsJson == null || accountsJson.isEmpty) return const [];

  final List<dynamic> decoded = jsonDecode(accountsJson);
  return decoded
      .map((e) => AccountInfo.fromJson(e as Map<String, dynamic>))
      .toList();
}

String? _resolveActiveUuid(
  String? storedActiveUuid,
  List<AccountInfo> accounts,
) {
  if (accounts.isEmpty) return null;
  if (storedActiveUuid != null &&
      accounts.any((account) => account.uuid == storedActiveUuid)) {
    return storedActiveUuid;
  }
  return accounts.first.uuid;
}

Future<AppSyncSnapshot> _loadInitialSyncSnapshot({
  required String dbPath,
  required String network,
  required String accountUuid,
}) async {
  try {
    final cached = await readCachedWalletBalance(
      dbPath: dbPath,
      network: network,
      accountUuid: accountUuid,
    );
    return AppSyncSnapshot(
      accountUuid: accountUuid,
      cachedBalance: cached,
      scannedHeight: 0,
      chainTipHeight: 0,
      percentage: 0,
      transparentBalance: BigInt.zero,
      saplingBalance: BigInt.zero,
      orchardBalance: BigInt.zero,
      ironwoodBalance: BigInt.zero,
      orchardLockedBalance: BigInt.zero,
      transparentPendingBalance: BigInt.zero,
      saplingPendingBalance: BigInt.zero,
      orchardPendingBalance: BigInt.zero,
      ironwoodPendingBalance: BigInt.zero,
      canShieldTransparentBalance: false,
      shieldTransparentFee: BigInt.zero,
      shieldTransparentAmount: BigInt.zero,
      spendableBalance: BigInt.zero,
      totalBalance: BigInt.zero,
      recentTransactions: const [],
    );
  } catch (e) {
    log('bootstrap: failed to load balance cache: $e');
    return AppSyncSnapshot.emptyForAccount(accountUuid);
  }
}

/// The saved NEAR swap privacy setting, off if never saved, or `null` when it
/// can't be read, which is neither on nor off (see `NearSwapPrivacyNotifier`).
Future<bool?> readNearSwapPrivacyPreference() async {
  const preferences = SharedPreferencesEnhancePirStore(
    key: kNearSwapPrivacyPreferenceKey,
  );
  try {
    return await preferences.readEnabled() ?? false;
  } catch (_) {
    return null;
  }
}
