import '../features/send/services/quantum_safe_operation_lifecycle.dart';
import 'dart:async';
import 'account_initialization_provider.dart';
import 'dart:convert';
import 'dart:io';

import 'dart:typed_data';

import '../services/voting/voting_file_cache.dart';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../features/ledger/services/ledger_operation_lifecycle.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../main.dart' show log;
import '../core/input/app_password_input_source.dart';
import '../app_bootstrap.dart';
import '../core/account_name_policy.dart';
import '../core/config/network_config.dart';
import '../core/profile_pictures.dart';
import '../core/layout/app_form_factor.dart';
import '../core/security/software_wallet_secret.dart';
import '../core/storage/app_secure_store.dart';
import '../core/storage/linux_keyring_coordinator.dart';
import '../core/storage/wallet_paths.dart';
import '../features/address_book/providers/address_book_provider.dart';
import '../features/home/services/nu9_preparation_dismissal.dart';
import '../features/payment_links/providers/gift_card_tracking_lifecycle_provider.dart';
import '../features/swap/providers/swap_activity_store.dart';
import '../features/send/services/recent_send_recipients.dart';
import '../features/migration/services/ironwood_migration_background_credential_store.dart';
import '../features/migration/services/ironwood_migration_operation_registry.dart';
import '../features/payment_links/providers/payment_link_claim_lifecycle_registry_provider.dart';
import '../features/payment_links/services/payment_link_received_store.dart';
import '../features/payment_links/models/vizor_payment_link.dart';
import '../features/payment_links/services/payment_link_recovery_store.dart';
import '../features/voting/voting_flow_models.dart';
import '../features/quantum_safe/post_quantum_native.dart' as rust_sync;
import '../rust/api/voting.dart' as rust_voting;
import '../rust/api/wallet.dart' as rust_wallet;
import '../rust/api/vault.dart' as rust_vault;
import 'account_models.dart';
import 'wallet_balance_cache_provider.dart';
import 'app_security_provider.dart';
import 'hide_balance_on_unlock_provider.dart';
import 'home_announcement_provider.dart';
import 'enhance_pir_provider.dart';
import 'pq_discovery_provider.dart';
import 'public_details_loads_provider.dart';
import 'network_privacy_provider.dart';
import 'rpc_endpoint_failover_provider.dart';
import 'rpc_endpoint_provider.dart';
import 'voting/voting_home_cache_provider.dart';
import 'voting/voting_share_tracking_registry_provider.dart';
import 'voting/voting_submission_guard_provider.dart';

export 'account_models.dart';

const _accountsKey = 'zcash_accounts';
const _activeAccountKey = 'zcash_active_account';
const _networkKey = 'zcash_wallet_network';
// Keep in sync with zcash_voting::storage::VotingDb::wallet_sidecar_path,
// which appends ".voting" to the wallet DB path for sidecar persistence.
const _votingSidecarSuffix = '.voting';
// Keep in sync with wallet::transparent_receive_cache::RECEIVE_CACHE_SIDECAR_SUFFIX.
const _receiveCacheSidecarSuffix = '.receive.redb';
const _sqliteCompanionSuffixes = ['', '-journal', '-wal', '-shm'];

const _duplicateSoftwareAccountImportMessage =
    'This account is already in your wallet.'; // l10n-ignore: matched against thrown text
const _duplicateKeystoneAccountImportMessage =
    'This Keystone account is already in your wallet.'; // l10n-ignore: matched against thrown text

const _duplicateLedgerAccountImportMessage =
    'This Ledger account is already in your wallet.'; // l10n-ignore: matched against thrown text

/// A wallet link was made on another Zcash network than this app or wallet.
class WalletLinkNetworkMismatchException implements Exception {
  const WalletLinkNetworkMismatchException(this.detail);

  /// Which network it disagrees with, for logs.
  final String detail;

  @override
  String toString() => detail;
}

class WalletCreationCurrentBlockHeightException implements Exception {
  const WalletCreationCurrentBlockHeightException(this.cause);

  final Object cause;

  @override
  String toString() => 'Could not fetch the current Zcash block height.'; // l10n-ignore: exception text; screens show onboardingBlockHeightRequired
}

/// Account setup may have created a DB account before storage failed. Keep
/// its password and recovery journal so unlock can finish the original setup.
class WalletAccountSetupInterruptedException implements Exception {
  const WalletAccountSetupInterruptedException(this.accountUuid, this.cause);

  final String? accountUuid;
  final Object cause;

  @override
  String toString() =>
      'Couldn’t finish saving your wallet. Close and reopen Vizor to finish setup.'; // l10n-ignore: exception text; screens map by type
}

class GiftClaimAccountCreatedException
    extends WalletAccountSetupInterruptedException {
  const GiftClaimAccountCreatedException(super.accountUuid, super.cause);

  @override
  String toString() => cause.toString();
}

/// A first-account operation was refused because the wallet DB may already
/// contain an account that is not represented in Dart state.
class WalletAccountStateUncertainException implements Exception {
  const WalletAccountStateUncertainException(this.cause);

  final Object cause;

  @override
  String toString() =>
      "Vizor couldn't verify the existing wallet. Close and reopen Vizor before trying again."; // l10n-ignore: exception text; screens map by type
}

/// A full wallet reset was refused because a Gift Card claim is still in
/// flight.
///
/// The per-account refusal is [PaymentLinkInFlightClaimsException]; a reset
/// destroys every account, so this one names no destination.
class WalletResetInFlightGiftCardClaimsException implements Exception {
  const WalletResetInFlightGiftCardClaimsException({required this.count});

  final int count;

  @override
  String toString() =>
      'A gift card is still being received. Wait for it to finish.'; // l10n-ignore: exception text; screens show walletResetGiftCardInFlight
}

/// Removal was confirmed against [confirmedCount] unshared Gift Cards, but
/// more became funded while pending work drained, or the recheck failed
/// ([count] is null); the user must confirm again.
class UnsharedGiftCardsChangedException implements Exception {
  const UnsharedGiftCardsChangedException({
    required this.confirmedCount,
    this.count,
  });

  final int confirmedCount;
  final int? count;

  @override
  String toString() => count == null
      ? "Couldn't recheck gift card links. Review the warning and confirm again." // l10n-ignore: exception text; dialogs show accountsRemoveGiftCards*
      : 'More gift card links were funded. Review the warning and confirm again.'; // l10n-ignore: exception text; dialogs show accountsRemoveGiftCards*
}

class WalletResetException implements Exception {
  const WalletResetException({required this.cause, required this.dbDeleted});

  final Object cause;
  final bool dbDeleted;

  @override
  String toString() => cause.toString();
}

class LinkedWalletAccountImport {
  const LinkedWalletAccountImport({
    required this.name,
    required this.birthdayHeight,
    required this.zip32AccountIndex,
    required this.isHardware,
    required this.isSeedAnchor,
    this.hardwareSignerKind,
    this.mnemonic,
    this.bip39Passphrase = '',
    this.ufvk,
    this.seedFingerprint,
    this.profilePictureId,
    this.sourceAccountUuid,
  });

  final String name;
  final int birthdayHeight;
  final int zip32AccountIndex;
  final bool isHardware;
  final bool isSeedAnchor;
  final HardwareSignerKind? hardwareSignerKind;
  final String? mnemonic;
  final String bip39Passphrase;
  final String? ufvk;
  final List<int>? seedFingerprint;
  final String? profilePictureId;
  final String? sourceAccountUuid;
}

class LinkedWalletAccountsImportResult {
  const LinkedWalletAccountsImportResult({
    required this.importedCount,
    required this.skippedDuplicateCount,
  });

  final int importedCount;
  final int skippedDuplicateCount;
}

/// A durable account recovery completed, even when its UUID was already known.
/// Claim recovery listens without creating a dependency back into this notifier.
final accountSetupRecoveryGenerationProvider =
    NotifierProvider<AccountSetupRecoveryGeneration, int>(
      AccountSetupRecoveryGeneration.new,
    );

class AccountSetupRecoveryGeneration extends Notifier<int> {
  @override
  int build() => 0;

  void completed() => state++;
}

class AccountNotifier extends AsyncNotifier<AccountState> {
  AccountNotifier() : _storage = AppSecureStore.instance;

  @visibleForTesting
  AccountNotifier.testing({required AppSecureStore store}) : _storage = store;

  final AppSecureStore _storage;

  @override
  FutureOr<AccountState> build() {
    final bootstrap = ref.watch(appBootstrapProvider);
    log(
      'AccountNotifier.build: bootstrapped accounts=${bootstrap.initialAccountState.accounts.length}',
    );
    return bootstrap.initialAccountState;
  }

  void _registerInitialAccounts(
    Iterable<String> uuids,
    AccountInitializationKind kind,
  ) {
    final existing = {
      for (final account in state.value?.accounts ?? const <AccountInfo>[])
        account.uuid,
    };
    final initialization = ref.read(accountInitializationProvider.notifier);
    for (final uuid in uuids) {
      if (!existing.contains(uuid)) initialization.register(uuid, kind);
    }
  }

  /// Create a new wallet with a fresh mnemonic. Returns the mnemonic.
  Future<String> createAccount({String? name}) => ref
      .read(linuxKeyringCoordinatorProvider)
      .runMutation(() => _createAccount(name: name));

  Future<String> _createAccount({String? name}) async {
    try {
      final dbPath = await _getDbPath();
      final endpoint = ref.read(rpcEndpointProvider);
      final network = endpoint.networkName;

      final birthday = await _fetchCreationBirthdayHeight();
      log('createAccount: birthday=$birthday');

      final accounts = state.value?.accounts ?? [];
      final accountName =
          name ??
          'Account ${accounts.length + 1}'; // l10n-ignore: log label or persisted default name

      String mnemonic;
      String accountUuid;
      String unifiedAddress;

      if (accounts.isEmpty) {
        // First account — create wallet (init DB + create account)
        await _replaceDbForFirstWallet(dbPath, network);
        final result = await rust_wallet.createWallet(
          network: network,
          dbPath: dbPath,
          birthdayHeight: birthday,
          accountName: accountName,
        );
        mnemonic = result.mnemonic;
        accountUuid = result.accountUuid;
        unifiedAddress = result.unifiedAddress;
        await _storage.writeString(_networkKey, network);
      } else {
        // Additional account — generate mnemonic + add to existing DB
        mnemonic = rust_wallet.generateMnemonic();
        final result = await rust_wallet.addAccount(
          dbPath: dbPath,
          network: network,
          name: accountName,
          mnemonic: mnemonic,
          bip39Passphrase: '',
          birthdayHeight: birthday,
        );
        accountUuid = result.accountUuid;
        unifiedAddress = result.unifiedAddress;
      }

      // Store mnemonic per-account
      await _storage.writeAccountMnemonic(accountUuid, mnemonic);

      // Update account list
      final newAccount = AccountInfo(
        uuid: accountUuid,
        name: accountName,
        order: accounts.length,
        isSeedAnchor: accounts.isEmpty,
      );
      final updatedAccounts = [...accounts, newAccount];
      await _saveAccounts(updatedAccounts);
      await _storage.writeString(_activeAccountKey, accountUuid);

      _registerInitialAccounts([
        accountUuid,
      ], AccountInitializationKind.created);
      state = AsyncData(
        AccountState(
          accounts: updatedAccounts,
          activeAccountUuid: accountUuid,
          activeAddress: unifiedAddress,
        ),
      );

      log('createAccount: success, uuid=$accountUuid');
      return mnemonic;
    } catch (e, st) {
      log('createAccount: ERROR: $e\n$st');
      rethrow;
    }
  }

  /// Create a new wallet/account from a caller-provided mnemonic.
  ///
  /// Used by onboarding flows that reveal the phrase before persisting the
  /// account. The mnemonic is only stored after the user confirms the final
  /// CTA, so the wallet is not created just by visiting the reveal screen.
  Future<void> createAccountFromMnemonic({
    required String mnemonic,
    String? name,
    String profilePictureId = kDefaultProfilePictureId,
  }) => ref
      .read(linuxKeyringCoordinatorProvider)
      .runMutation(
        () => _createAccountFromMnemonic(
          mnemonic: mnemonic,
          name: name,
          profilePictureId: profilePictureId,
        ),
      );

  /// Creates an account whose backup and education are completed from Home.
  /// Generate only within the credential/mutation boundary, never in a route.
  Future<void> createAccountForDeferredSetup({
    required String name,
    required String profilePictureId,
  }) => ref.read(linuxKeyringCoordinatorProvider).runMutation(() async {
    if (state.value == null || !_storage.hasSessionPassword) {
      throw StateError('An unlocked session is required to create an account.');
    }
    final pending = await _storage.readSecretStringWithOptions(
      kPendingAccountMnemonicStorageKey,
      requireUnlockedSession: true,
    );
    if (pending != null) {
      throw const WalletAccountSetupInterruptedException(
        null,
        'Finish the pending account recovery before creating another account.',
      );
    }
    await _createAccountFromMnemonic(
      mnemonic: rust_wallet.generateMnemonic(),
      name: name,
      profilePictureId: profilePictureId,
      deferSetup: true,
    );
  });

  Future<void> _createAccountFromMnemonic({
    required String mnemonic,
    String? name,
    String profilePictureId = kDefaultProfilePictureId,
    bool deferSetup = false,
  }) async {
    String? firstWalletDbPath;
    String? firstWalletNetwork;
    String? deferredSetupDbPath;
    String? deferredSetupNetwork;
    Set<String> previousAccountUuids = const {};
    String? createdAccountUuid;
    try {
      final dbPath = await _getDbPath();
      final endpoint = ref.read(rpcEndpointProvider);
      final network = endpoint.networkName;

      final birthday = await _fetchCreationBirthdayHeight();
      log('createAccountFromMnemonic: birthday=$birthday');

      final accounts = state.value?.accounts ?? [];
      final accountName = normalizeAccountName(
        name ??
            'Account ${accounts.length + 1}', // l10n-ignore: log label or persisted default name
      );
      validateAccountName(accountName);
      if (!isKnownProfilePictureId(profilePictureId)) {
        throw ArgumentError.value(
          profilePictureId,
          'profilePictureId',
          'Unknown profile picture id',
        );
      }
      final normalizedProfilePictureId = normalizeProfilePictureId(
        profilePictureId,
      );

      late final String accountUuid;
      late final String unifiedAddress;

      if (accounts.isEmpty) await _assertFirstWalletDbIsEmpty(dbPath, network);
      if (deferSetup) {
        deferredSetupDbPath = dbPath;
        deferredSetupNetwork = network;
        previousAccountUuids = accounts.map((account) => account.uuid).toSet();
      }
      if (accounts.isEmpty || deferSetup) {
        await _recordPendingSoftwareSetup(
          mnemonic: mnemonic,
          network: network,
          name: accountName,
          profilePictureId: normalizedProfilePictureId,
          deferSetup: deferSetup,
        );
      }
      if (accounts.isEmpty) {
        firstWalletDbPath = dbPath;
        firstWalletNetwork = network;
        await _deleteExistingDb(dbPath);
        final result = await rust_wallet.importWallet(
          mnemonic: mnemonic,
          bip39Passphrase: '',
          birthdayHeight: birthday,
          network: network,
          dbPath: dbPath,
          accountName: accountName,
        );
        accountUuid = result.accountUuid;
        unifiedAddress = result.unifiedAddress;
        await _storage.writeString(_networkKey, network);
      } else {
        final result = await rust_wallet.addAccount(
          dbPath: dbPath,
          network: network,
          name: accountName,
          mnemonic: mnemonic,
          bip39Passphrase: '',
          birthdayHeight: birthday,
        );
        accountUuid = result.accountUuid;
        unifiedAddress = result.unifiedAddress;
      }

      createdAccountUuid = accountUuid;
      await _storage.writeAccountMnemonic(accountUuid, mnemonic);

      final newAccount = AccountInfo(
        uuid: accountUuid,
        name: accountName,
        order: accounts.length,
        isSeedAnchor: accounts.isEmpty,
        profilePictureId: normalizedProfilePictureId,
        setupPending: deferSetup,
        giftEducationPending: deferSetup,
      );
      final updatedAccounts = [...accounts, newAccount];
      await _saveAccounts(updatedAccounts);
      await _storage.writeString(_activeAccountKey, accountUuid);
      if (deferSetup) {
        // A leftover completed journal must not later retarget the account the
        // user selected or re-enable completed Home guidance.
        await _recordPendingSoftwareSetup(
          mnemonic: mnemonic,
          network: network,
          name: accountName,
          profilePictureId: normalizedProfilePictureId,
          deferSetup: true,
          completed: true,
        );
      }

      _registerInitialAccounts([
        accountUuid,
      ], AccountInitializationKind.created);
      state = AsyncData(
        AccountState(
          accounts: updatedAccounts,
          activeAccountUuid: accountUuid,
          activeAddress: unifiedAddress,
        ),
      );

      if (accounts.isEmpty || deferSetup) await _clearPendingAccountSetup();

      log('createAccountFromMnemonic: success, uuid=$accountUuid');
    } catch (e, st) {
      if (deferredSetupDbPath != null) {
        await _preservePartialDeferredSetup(
          deferredSetupDbPath,
          deferredSetupNetwork!,
          previousAccountUuids,
          createdAccountUuid,
          e,
          st,
        );
      } else if (firstWalletDbPath != null) {
        await _preservePartialFirstWalletSetup(
          firstWalletDbPath,
          firstWalletNetwork!,
          e,
          st,
        );
      }
      log('createAccountFromMnemonic: ERROR: $e\n$st');
      rethrow;
    }
  }

  /// Creates the first account while claiming a Gift Card, in an order where
  /// no interruption leaves an account without its secret passphrase: the
  /// passphrase goes to a pending key, then the account is created, then the
  /// passphrase and account metadata are saved. The account stays
  /// [AccountInfo.setupPending] until it is backed up.
  ///
  /// Any failure once the account may exist throws
  /// [GiftClaimAccountCreatedException].
  Future<String> createGiftClaimAccount({
    required String name,
    required String profilePictureId,
    required VizorPaymentLink link,
  }) => ref
      .read(linuxKeyringCoordinatorProvider)
      .runMutation(
        () => _createGiftClaimAccount(
          name: name,
          profilePictureId: profilePictureId,
          link: link,
        ),
      );

  Future<String> _createGiftClaimAccount({
    required String name,
    required String profilePictureId,
    required VizorPaymentLink link,
  }) async {
    validateAccountName(name);
    final accountName = normalizeAccountName(name);
    final giftProfilePictureId = normalizeProfilePictureId(profilePictureId);
    final current = state.value;
    if (current == null || !_storage.hasSessionPassword) {
      throw StateError('An unlocked session is required to create an account.');
    }
    final firstAccount = current.accounts.isEmpty;
    final dbPath = await _getDbPath();
    final network = ref.read(rpcEndpointProvider).networkName;
    if (link.network != network) {
      throw StateError('Gift Card network does not match the wallet.');
    }
    if (firstAccount) await _assertFirstWalletDbIsEmpty(dbPath, network);
    if (!firstAccount &&
        await _storage.readSecretStringWithOptions(
              kPendingAccountMnemonicStorageKey,
              requireUnlockedSession: true,
            ) !=
            null) {
      throw StateError(
        'Finish the pending account recovery before creating another account.',
      );
    }
    final birthday = await _fetchCreationBirthdayHeight();
    // Bootstrap must know the DB network even if creation or later saves stop.
    if (firstAccount) await _storage.writeString(_networkKey, network);
    final mnemonic = rust_wallet.generateMnemonic();
    await _storage.writeSecretString(
      kPendingAccountMnemonicStorageKey,
      jsonEncode({
        'mnemonic': mnemonic,
        'network': network,
        'name': accountName,
        'profilePictureId': giftProfilePictureId,
        'giftLink': link.toRecoveryUri().toString(),
        'giftAddress': link.address,
        'giftCreatedAt': link.createdAt.toIso8601String(),
        'giftIsCreatedAtProvisional': link.isCreatedAtProvisional,
      }),
    );

    final String createdUuid;
    final String createdAddress;
    try {
      if (firstAccount) {
        await _deleteExistingDb(dbPath);
        final created = await rust_wallet.importWallet(
          mnemonic: mnemonic,
          bip39Passphrase: '',
          birthdayHeight: birthday,
          network: network,
          dbPath: dbPath,
          accountName: accountName,
        );
        createdUuid = created.accountUuid;
        createdAddress = created.unifiedAddress;
      } else {
        final created = await rust_wallet.addAccount(
          dbPath: dbPath,
          network: network,
          name: accountName,
          mnemonic: mnemonic,
          bip39Passphrase: '',
          birthdayHeight: birthday,
        );
        createdUuid = created.accountUuid;
        createdAddress = created.unifiedAddress;
      }
    } catch (error, stackTrace) {
      // Roll back only when the DB provably holds no account.
      final listed = await _listAccountsAfterFailedCreate(dbPath, network);
      if (listed != null && listed.isEmpty) rethrow;
      rust_wallet.AccountInfo? matchingAccount;
      var lookupCompleted = false;
      if (listed != null) {
        try {
          final matchingUuid = await rust_wallet.findSoftwareAccountForMnemonic(
            mnemonic: mnemonic,
            network: network,
            dbPath: dbPath,
            zip32AccountIndex: 0,
          );
          lookupCompleted = true;
          matchingAccount = listed
              .where((account) => account.uuid == matchingUuid)
              .firstOrNull;
        } catch (lookupError) {
          log(
            'createGiftClaimAccount: created account lookup failed: $lookupError',
          );
        }
      }
      if (!firstAccount && lookupCompleted && matchingAccount == null) {
        await _storage.delete(kPendingAccountMnemonicStorageKey);
        Error.throwWithStackTrace(error, stackTrace);
      }
      final uuid = matchingAccount?.uuid;
      if (matchingAccount != null) {
        try {
          final address = await rust_wallet.getUnifiedAddress(
            dbPath: dbPath,
            network: network,
            accountUuid: matchingAccount.uuid,
          );
          _publishCreatedGiftAccount(
            matchingAccount.uuid,
            address,
            accountName,
            giftProfilePictureId,
          );
        } catch (addressError) {
          // The account already exists. Preserve its journal and the original
          // created-account outcome so the caller cannot retry as a new import.
          log(
            'createGiftClaimAccount: recovery address unavailable: $addressError',
          );
        }
      }
      log('createGiftClaimAccount: account state unknown after: $error');
      Error.throwWithStackTrace(
        GiftClaimAccountCreatedException(uuid, error),
        stackTrace,
      );
    }

    final uuid = createdUuid;
    try {
      await _storage.writeAccountMnemonic(uuid, mnemonic);
      await _saveAccounts([
        ...current.accounts,
        _giftAccount(uuid, accountName, giftProfilePictureId),
      ]);
      await _storage.writeString(_activeAccountKey, uuid);
      await ref
          .read(paymentLinkReceivedStoreProvider)
          .saveReady(link, setupAccountUuid: uuid);
    } catch (error, stackTrace) {
      // Publish the account so a retry cannot recreate the DB; the pending
      // passphrase is attached on the next unlock.
      _publishCreatedGiftAccount(
        uuid,
        createdAddress,
        accountName,
        giftProfilePictureId,
      );
      log('createGiftClaimAccount: saving the new account failed: $error');
      Error.throwWithStackTrace(
        GiftClaimAccountCreatedException(uuid, error),
        stackTrace,
      );
    }
    _publishCreatedGiftAccount(
      uuid,
      createdAddress,
      accountName,
      giftProfilePictureId,
    );
    log('createGiftClaimAccount: success, uuid=$uuid');
    return uuid;
  }

  /// Called only after the card and its receiving account are durable.
  Future<void> clearPendingGiftAccountSetup({
    required String accountUuid,
  }) async {
    final pending = await _storage.readSecretStringWithOptions(
      kPendingAccountMnemonicStorageKey,
      requireUnlockedSession: true,
    );
    if (pending != null) {
      final draft = jsonDecode(pending) as Map<String, dynamic>;
      final card = await ref
          .read(paymentLinkReceivedStoreProvider)
          .find(draft['giftAddress'] as String);
      if (card?.setupAccountUuid != accountUuid) {
        throw StateError('Gift Card receiving account was not saved.');
      }
      await _storage.delete(kPendingAccountMnemonicStorageKey);
    }
    await _storage.delete(kGiftWalletSetupStartedStorageKey);
  }

  AccountInfo _giftAccount(String uuid, String name, String profilePictureId) =>
      AccountInfo(
        uuid: uuid,
        name: name,
        profilePictureId: profilePictureId,
        order: state.value?.accounts.where((a) => a.uuid != uuid).length ?? 0,
        isSeedAnchor:
            state.value?.accounts.every((a) => a.uuid == uuid) ?? true,
        setupPending: true,
        giftEducationPending: true,
      );

  void _publishCreatedGiftAccount(
    String uuid,
    String address,
    String name,
    String profilePictureId,
  ) {
    _registerInitialAccounts([uuid], AccountInitializationKind.created);
    state = AsyncData(
      AccountState(
        accounts: [
          ...?state.value?.accounts.where((account) => account.uuid != uuid),
          _giftAccount(uuid, name, profilePictureId),
        ],
        activeAccountUuid: uuid,
        activeAddress: address,
      ),
    );
  }

  /// Null when the DB cannot be read, which is not proof it is empty.
  Future<List<rust_wallet.AccountInfo>?> _listAccountsAfterFailedCreate(
    String dbPath,
    String network,
  ) async {
    try {
      if (!rust_wallet.walletExists(dbPath: dbPath)) return const [];
      return await rust_wallet.listAccounts(dbPath: dbPath, network: network);
    } catch (error) {
      log('createGiftClaimAccount: account listing failed: $error');
      return null;
    }
  }

  /// Attaches a pending secret passphrase to the account it derives, after a
  /// Gift Card setup stopped between creating the account and saving it.
  /// A passphrase no account derives from cannot hold funds and is dropped.
  Future<void> recoverPendingAccountMnemonic() => ref
      .read(linuxKeyringCoordinatorProvider)
      .runMutation(_recoverPendingAccountMnemonic);

  Future<void> _recoverPendingAccountMnemonic() async {
    final sessionGeneration = _storage.sessionGeneration;
    void requireCurrentSession() {
      if (!_storage.isSessionGenerationCurrent(sessionGeneration) ||
          !_storage.hasSessionPassword) {
        throw const SecureStorageSessionChangedException();
      }
    }

    final pending = await _storage.readSecretStringWithOptions(
      kPendingAccountMnemonicStorageKey,
      requireUnlockedSession: true,
    );
    if (pending == null || pending.isEmpty) return;
    final draft = jsonDecode(pending) as Map<String, dynamic>;
    if (draft['kind'] == 'software') {
      await _recoverPendingSoftwareSetup(draft, requireCurrentSession);
      return;
    }
    if (draft['kind'] == 'linked') {
      await _recoverPendingLinkedSetup(draft, requireCurrentSession);
      return;
    }
    final mnemonic = draft['mnemonic'] as String;
    final savedMetadata = await _storage.readString(_accountsKey);
    final metadataUuids = savedMetadata == null
        ? <String>{}
        : {
            for (final account in jsonDecode(savedMetadata) as List)
              account['uuid'] as String,
          };
    final dbPath = await _getDbPath();
    final network = draft['network'] as String;
    final uuid = await rust_wallet.findSoftwareAccountForMnemonic(
      mnemonic: mnemonic,
      network: network,
      dbPath: dbPath,
      zip32AccountIndex: 0,
    );
    if (uuid != null) {
      await _restoreAccountSecretIfMissing(
        uuid: uuid,
        secret: SoftwareWalletSecret(mnemonic: mnemonic),
        dbPath: dbPath,
        network: network,
        zip32AccountIndex: 0,
        requireCurrentSession: requireCurrentSession,
      );
      final current = state.value ?? const AccountState();
      if (!current.accounts.any((account) => account.uuid == uuid)) {
        log(
          'recoverPendingAccountMnemonic: derived account $uuid is missing '
          'from account state; preserving pending passphrase',
        );
        return;
      }
      final accounts = [
        for (final account in current.accounts)
          account.uuid == uuid
              ? account.copyWith(
                  name: metadataUuids.contains(uuid)
                      ? null
                      : draft['name'] as String,
                  profilePictureId: metadataUuids.contains(uuid)
                      ? null
                      : draft['profilePictureId'] as String,
                  setupPending: metadataUuids.contains(uuid) ? null : true,
                  giftEducationPending: metadataUuids.contains(uuid)
                      ? null
                      : true,
                )
              : account,
      ];
      // Persist the backup-required marker before deleting the recovery key.
      // This is also required when the account mnemonic was already attached:
      // account JSON may have failed to save immediately before a restart.
      requireCurrentSession();
      await _saveAccounts(accounts);
      requireCurrentSession();
      final link = VizorPaymentLink.parse(draft['giftLink'] as String)
          .withResolvedMetadata(
            address: draft['giftAddress'] as String,
            createdAt: DateTime.parse(draft['giftCreatedAt'] as String),
            isCreatedAtProvisional: draft['giftIsCreatedAtProvisional'] as bool,
          );
      final cards = ref.read(paymentLinkReceivedStoreProvider);
      final card = await cards.find(link.address);
      if ((card?.setupAccountUuid != null && card!.setupAccountUuid != uuid) ||
          (card?.destinationAccountUuid != null &&
              card!.destinationAccountUuid != uuid)) {
        throw StateError('Gift Card belongs to a different receiving account.');
      }
      requireCurrentSession();
      if (card?.setupAccountUuid == null) {
        await cards.saveReady(link, setupAccountUuid: uuid);
      }
      // Finish the interrupted account selection before clearing its journal.
      // A still-valid previous UUID otherwise wins on the next bootstrap.
      requireCurrentSession();
      await _storage.writeString(_activeAccountKey, uuid);
      requireCurrentSession();
      state = AsyncData(
        AccountState(
          accounts: accounts,
          activeAccountUuid: uuid,
          activeAddress: current.activeAccountUuid == uuid
              ? current.activeAddress
              : null,
        ),
      );
      log('recoverPendingAccountMnemonic: recovered $uuid');
    }
    requireCurrentSession();
    await _storage.delete(kPendingAccountMnemonicStorageKey);
    await _storage.delete(kGiftWalletSetupStartedStorageKey);
    ref.read(accountSetupRecoveryGenerationProvider.notifier).completed();
  }

  /// Import a wallet from mnemonic.
  Future<void> importAccount({
    required String mnemonic,
    String bip39Passphrase = '',
    int? birthdayHeight,
    String? name,
    String profilePictureId = kDefaultProfilePictureId,
    List<int> additionalAccountIndices = const [],
  }) => ref
      .read(linuxKeyringCoordinatorProvider)
      .runMutation(
        () => _importAccount(
          mnemonic: mnemonic,
          bip39Passphrase: bip39Passphrase,
          birthdayHeight: birthdayHeight,
          name: name,
          profilePictureId: profilePictureId,
          additionalAccountIndices: additionalAccountIndices,
        ),
      );

  Future<void> _importAccount({
    required String mnemonic,
    String bip39Passphrase = '',
    int? birthdayHeight,
    String? name,
    String profilePictureId = kDefaultProfilePictureId,
    List<int> additionalAccountIndices = const [],
  }) async {
    String? firstWalletDbPath;
    String? firstWalletNetwork;
    try {
      final dbPath = await _getDbPath();
      final endpoint = ref.read(rpcEndpointProvider);
      final network = (state.value?.accounts ?? const <AccountInfo>[]).isEmpty
          ? endpoint.networkName
          : await _getNetwork();
      final accounts = state.value?.accounts ?? [];
      final accountName = normalizeAccountName(
        name ??
            'Account ${accounts.length + 1}', // l10n-ignore: log label or persisted default name
      );
      validateAccountName(accountName);
      if (!isKnownProfilePictureId(profilePictureId)) {
        throw ArgumentError.value(
          profilePictureId,
          'profilePictureId',
          'Unknown profile picture id',
        );
      }
      final normalizedProfilePictureId = normalizeProfilePictureId(
        profilePictureId,
      );
      final isFirstWalletAccount = accounts.isEmpty;
      final previousActiveAccountUuid = state.value?.activeAccountUuid;
      final previousActiveAddress = state.value?.activeAddress;

      if (isFirstWalletAccount) {
        await _assertFirstWalletDbIsEmpty(dbPath, network);
        await _recordPendingSoftwareSetup(
          mnemonic: mnemonic,
          bip39Passphrase: bip39Passphrase,
          network: network,
          name: accountName,
          profilePictureId: normalizedProfilePictureId,
        );
        firstWalletDbPath = dbPath;
        firstWalletNetwork = network;
        await _deleteExistingDb(dbPath);
      }

      final result = await rust_wallet.importSoftwareWalletWithAccountDiscovery(
        mnemonic: mnemonic,
        bip39Passphrase: bip39Passphrase,
        birthdayHeight: birthdayHeight != null
            ? BigInt.from(birthdayHeight)
            : null,
        network: network,
        dbPath: dbPath,
        firstAccountName: accountName,
        isFirstWalletAccount: isFirstWalletAccount,
        nextAccountNumber: accounts.length + 1,
        additionalAccountIndices: additionalAccountIndices,
      );
      if (result.accounts.isEmpty) {
        throw StateError('Software wallet import did not return an account.');
      }
      if (isFirstWalletAccount) {
        await _storage.writeString(_networkKey, network);
      }

      for (final account in result.accounts) {
        await _storage.writeAccountMnemonic(
          account.accountUuid,
          mnemonic,
          bip39Passphrase: bip39Passphrase,
        );
      }

      final importedAccounts = [
        for (var i = 0; i < result.accounts.length; i++)
          AccountInfo(
            uuid: result.accounts[i].accountUuid,
            name: result.accounts[i].name,
            order: accounts.length + i,
            isSeedAnchor: result.accounts[i].isSeedAnchor,
            zip32AccountIndex: result.accounts[i].zip32AccountIndex,
            profilePictureId: i == 0
                ? normalizedProfilePictureId
                : kDefaultProfilePictureId,
          ),
      ];
      final updatedAccounts = [...accounts, ...importedAccounts];
      await _saveAccounts(updatedAccounts);
      final activeAccountUuid = result.didImportPrimaryAccount
          ? result.accounts.first.accountUuid
          : previousActiveAccountUuid;
      final activeAddress = result.didImportPrimaryAccount
          ? result.accounts.first.unifiedAddress
          : previousActiveAddress;
      if (activeAccountUuid == null) {
        await _storage.delete(_activeAccountKey);
      } else if (result.didImportPrimaryAccount) {
        await _storage.writeString(_activeAccountKey, activeAccountUuid);
      }

      _registerInitialAccounts(
        importedAccounts.map((a) => a.uuid),
        AccountInitializationKind.restored,
      );
      state = AsyncData(
        AccountState(
          accounts: updatedAccounts,
          activeAccountUuid: activeAccountUuid,
          activeAddress: activeAddress,
        ),
      );

      if (isFirstWalletAccount) await _clearPendingAccountSetup();

      log(
        'importAccount: success, active=$activeAccountUuid, '
        'accounts=${result.accounts.map((a) => a.zip32AccountIndex).join(',')}',
      );
    } catch (e, st) {
      if (firstWalletDbPath != null) {
        await _preservePartialFirstWalletSetup(
          firstWalletDbPath,
          firstWalletNetwork!,
          e,
          st,
        );
      }
      log('importAccount: ERROR: $e\n$st');
      rethrow;
    }
  }

  Future<void> _recordPendingSoftwareSetup({
    required String mnemonic,
    String bip39Passphrase = '',
    required String network,
    required String name,
    required String profilePictureId,
    bool deferSetup = false,
    bool completed = false,
  }) async {
    await _storage.writeString(_networkKey, network);
    await _storage.writeSecretString(
      kPendingAccountMnemonicStorageKey,
      jsonEncode({
        'kind': 'software',
        'mnemonic': SoftwareWalletSecret(
          mnemonic: mnemonic,
          bip39Passphrase: bip39Passphrase,
        ).encodeForStorage(),
        'network': network,
        'name': name,
        'profilePictureId': profilePictureId,
        if (deferSetup) 'deferSetup': true,
        if (completed) 'completed': true,
      }),
    );
  }

  Future<void> _recordPendingLinkedSetup(
    String network,
    List<LinkedWalletAccountImport> inputs,
  ) => _storage.writeSecretString(
    kPendingAccountMnemonicStorageKey,
    jsonEncode({
      'kind': 'linked',
      'network': network,
      'accounts': [
        for (final input in inputs)
          {
            'isHardware': input.isHardware,
            if (input.isHardware) ...{
              'hardwareSignerKind':
                  (input.hardwareSignerKind ?? HardwareSignerKind.keystone)
                      .name,
              'birthdayHeight': input.birthdayHeight,
            },
            if (input.isHardware)
              'ufvk': input.ufvk
            else
              'mnemonic': SoftwareWalletSecret(
                mnemonic: input.mnemonic ?? '',
                bip39Passphrase: input.bip39Passphrase,
              ).encodeForStorage(),
            'index': input.zip32AccountIndex,
            'name': input.name,
            'profilePictureId': normalizeProfilePictureId(
              input.profilePictureId ?? kDefaultProfilePictureId,
            ),
            'sourceAccountUuid': input.sourceAccountUuid,
          },
      ],
    }),
  );

  Future<void> _recordPendingHardwareSetup({
    required String network,
    required String name,
    required String profilePictureId,
    required String ufvk,
    required int zip32AccountIndex,
    required int birthdayHeight,
    required HardwareSignerKind hardwareSignerKind,
    List<int>? seedFingerprint,
    LedgerConnectionTransport? ledgerLastTransport,
    String? ledgerDeviceId,
    String? ledgerDeviceName,
    String? ledgerDeviceModel,
  }) => _storage.writeSecretString(
    kPendingAccountMnemonicStorageKey,
    jsonEncode({
      'kind': 'linked',
      'network': network,
      'accounts': [
        {
          'isHardware': true,
          'ufvk': ufvk,
          'index': zip32AccountIndex,
          'name': name,
          'profilePictureId': profilePictureId,
          'sourceAccountUuid': null,
          'hardwareSignerKind': hardwareSignerKind.name,
          'seedFingerprint': ?seedFingerprint,
          'birthdayHeight': birthdayHeight,
          'ledgerLastTransport': ledgerLastTransport?.name,
          'ledgerDeviceId': ledgerDeviceId,
          'ledgerDeviceName': ledgerDeviceName,
          'ledgerDeviceModel': ledgerDeviceModel,
        },
      ],
    }),
  );

  Future<void> _recoverPendingLinkedSetup(
    Map<String, dynamic> draft,
    void Function() requireCurrentSession,
  ) async {
    final current = state.value;
    if (current == null || !current.hasAccounts) return;
    final dbPath = await _getDbPath();
    final network = draft['network'] as String;
    final saved = await _storage.readString(_accountsKey);
    final savedUuids = {
      for (final item in saved == null ? const [] : jsonDecode(saved) as List)
        item['uuid'] as String,
    };
    final entries = (draft['accounts'] as List).cast<Map<String, dynamic>>();
    final hardwareUuidsByUfvk = <String, String>{};
    if (entries.any(
      (entry) =>
          entry['isHardware'] == true &&
          HardwareSignerKind.fromJson(entry['hardwareSignerKind']) !=
              HardwareSignerKind.vault,
    )) {
      // Vault exports omit Sapling and can look like a same-seed Keystone.
      for (final account in current.accounts.where(
        (item) => item.isHardware && !item.isVaultSigner,
      )) {
        final ufvk = await rust_wallet.getAccountUfvk(
          dbPath: dbPath,
          network: network,
          accountUuid: account.uuid,
        );
        requireCurrentSession();
        hardwareUuidsByUfvk[ufvk] = account.uuid;
      }
    }
    final recovered = <String, AccountInfo>{};
    for (final input in entries) {
      final isHardware = input['isHardware'] as bool;
      final secret = isHardware
          ? null
          : SoftwareWalletSecret.decode(input['mnemonic'] as String);
      final index = input['index'] as int;
      final journalKind = !isHardware
          ? null
          : input.containsKey('hardwareSignerKind')
          ? HardwareSignerKind.fromJson(input['hardwareSignerKind']) ??
                HardwareSignerKind.unavailable
          : HardwareSignerKind.keystone;
      String? uuid;
      if (journalKind == HardwareSignerKind.vault) {
        final fingerprint = input['seedFingerprint'];
        if (index != 0 ||
            input['ufvk'] is! String ||
            fingerprint is! List ||
            fingerprint.length != 32 ||
            fingerprint.any((byte) => byte is! int || byte < 0 || byte > 255)) {
          throw StateError('Vault account recovery metadata is invalid.');
        }
        _requireVaultAccountNetwork(network, await _getNetwork());
        requireCurrentSession();

        // The setup journal contains the complete Vault key. Match it against
        // the native identity even when several Vault accounts use index zero.
        final seedFingerprint = Uint8List.fromList(fingerprint.cast<int>());
        for (final candidate in current.accounts) {
          if (!candidate.isVaultSigner ||
              candidate.zip32AccountIndex != index) {
            continue;
          }
          final matches = await rust_vault.vaultAccountIdentityMatches(
            dbPath: dbPath,
            walletNetwork: network,
            accountUuid: candidate.uuid,
            accountIndex: index,
            ufvk: input['ufvk'] as String,
            seedFingerprint: seedFingerprint,
          );
          requireCurrentSession();
          if (!matches) continue;
          if (uuid != null) {
            throw StateError('Vault account recovery identity is ambiguous.');
          }
          uuid = candidate.uuid;
        }
        _requireVaultAccountNetwork(network, await _getNetwork());
        requireCurrentSession();
      } else if (isHardware) {
        uuid = hardwareUuidsByUfvk[input['ufvk'] as String];
      } else {
        uuid = await rust_wallet.findSoftwareAccountForMnemonic(
          mnemonic: secret!.encodeForStorage(),
          network: network,
          dbPath: dbPath,
          zip32AccountIndex: index,
        );
      }
      // An interrupted package may contain entries not yet imported. Never
      // create them during unlock; restore only accounts present in this DB.
      if (uuid == null) continue;
      final account = current.accounts
          .where((item) => item.uuid == uuid)
          .firstOrNull;
      if (account == null || account.isHardware != isHardware) {
        throw StateError('Linked account recovery does not match the wallet.');
      }
      if (isHardware) {
        if (journalKind == HardwareSignerKind.unavailable ||
            journalKind != account.hardwareSignerKind ||
            account.zip32AccountIndex != index) {
          throw StateError(
            'Linked account recovery does not match the authoritative signer.',
          );
        }
      }
      if (secret != null) {
        await _restoreAccountSecretIfMissing(
          uuid: uuid,
          secret: secret,
          dbPath: dbPath,
          network: network,
          zip32AccountIndex: index,
          requireCurrentSession: requireCurrentSession,
        );
      }
      recovered[uuid] = savedUuids.contains(uuid)
          ? account
          : account.copyWith(
              name: input['name'] as String,
              profilePictureId: input['profilePictureId'] as String,
              ledgerLastTransport: LedgerConnectionTransport.fromJson(
                input['ledgerLastTransport'],
              ),
              ledgerDeviceId: input['ledgerDeviceId'] as String?,
              ledgerDeviceName: input['ledgerDeviceName'] as String?,
              ledgerDeviceModel: input['ledgerDeviceModel'] as String?,
              walletLinkSourceAccountUuid:
                  input['sourceAccountUuid'] as String?,
            );
    }
    // A completed setup journal can survive cleanup failure. Accounts saved
    // afterward do not need entries in that older journal to unlock safely.
    if (current.accounts.any(
      (account) =>
          !savedUuids.contains(account.uuid) &&
          !recovered.containsKey(account.uuid),
    )) {
      throw StateError('A linked account is missing its recovery data.');
    }
    final accounts = [
      for (final account in current.accounts)
        recovered[account.uuid] ?? account,
    ];
    requireCurrentSession();
    await _saveAccounts(accounts);
    if (current.activeAccountUuid case final uuid?) {
      await _storage.writeString(_activeAccountKey, uuid);
    }
    requireCurrentSession();
    state = AsyncData(current.copyWith(accounts: accounts));
    await _storage.delete(kPendingAccountMnemonicStorageKey);
    await _storage.delete(kGiftWalletSetupStartedStorageKey);
    ref.read(accountSetupRecoveryGenerationProvider.notifier).completed();
  }

  Future<void> _preservePartialFirstWalletSetup(
    String dbPath,
    String network,
    Object error,
    StackTrace stack,
  ) async {
    final listed = await _listAccountsAfterFailedCreate(dbPath, network);
    if (listed == null || listed.isNotEmpty) {
      // A possibly created account keeps its credential and recovery material.
      // Bootstrap lists it, and unlock finishes its original storage writes.
      Error.throwWithStackTrace(
        WalletAccountSetupInterruptedException(null, error),
        stack,
      );
    }
  }

  Future<void> _preservePartialDeferredSetup(
    String dbPath,
    String network,
    Set<String> previousUuids,
    String? createdUuid,
    Object error,
    StackTrace stack,
  ) async {
    if (createdUuid != null) {
      Error.throwWithStackTrace(
        WalletAccountSetupInterruptedException(createdUuid, error),
        stack,
      );
    }
    final listed = await _listAccountsAfterFailedCreate(dbPath, network);
    final added = listed
        ?.where((account) => !previousUuids.contains(account.uuid))
        .toList();
    if (listed == null || added!.isNotEmpty) {
      Error.throwWithStackTrace(
        WalletAccountSetupInterruptedException(
          added?.length == 1 ? added!.single.uuid : null,
          error,
        ),
        stack,
      );
    }
    // No new account exists. Remove its draft before permitting a fresh seed.
    try {
      await _storage.delete(kPendingAccountMnemonicStorageKey);
    } catch (cleanupError) {
      Error.throwWithStackTrace(
        WalletAccountSetupInterruptedException(null, cleanupError),
        stack,
      );
    }
  }

  Future<void> _clearPendingAccountSetup() async {
    try {
      await _storage.delete(kPendingAccountMnemonicStorageKey);
      await _storage.delete(kGiftWalletSetupStartedStorageKey);
    } catch (error) {
      // The secrets and metadata are durable; unlock can retry this cleanup.
      log('Account setup journal cleanup failed: ${error.runtimeType}');
    }
  }

  Future<void> _restoreAccountSecretIfMissing({
    required String uuid,
    required SoftwareWalletSecret secret,
    required String dbPath,
    required String network,
    required int zip32AccountIndex,
    required void Function() requireCurrentSession,
  }) async {
    final stored = await _storage.readAccountMnemonicBytes(
      uuid,
      requireUnlockedSession: true,
    );
    final attached = stored != null && stored.isNotEmpty;
    try {
      if (attached) {
        final attachedUuid = await rust_wallet.findSoftwareAccountForMnemonic(
          mnemonic: utf8.decode(stored),
          network: network,
          dbPath: dbPath,
          zip32AccountIndex: zip32AccountIndex,
        );
        if (attachedUuid != uuid) {
          throw StateError('Stored passphrase does not match the account.');
        }
      }
    } finally {
      stored?.fillRange(0, stored.length, 0);
    }
    requireCurrentSession();
    if (!attached) {
      await _storage.writeAccountMnemonic(
        uuid,
        secret.mnemonic,
        bip39Passphrase: secret.bip39Passphrase,
      );
    }
  }

  Future<void> _recoverPendingSoftwareSetup(
    Map<String, dynamic> draft,
    void Function() requireCurrentSession,
  ) async {
    final current = state.value;
    if (current == null || !current.hasAccounts) return;
    final secret = SoftwareWalletSecret.decode(draft['mnemonic'] as String);
    final dbPath = await _getDbPath();
    final network = draft['network'] as String;
    String? deferredUuid;
    if (draft['deferSetup'] == true) {
      final uuid = await rust_wallet.findSoftwareAccountForMnemonic(
        mnemonic: secret.encodeForStorage(),
        network: network,
        dbPath: dbPath,
        zip32AccountIndex: 0,
      );
      requireCurrentSession();
      deferredUuid = uuid;
      if (uuid == null) {
        // The interrupted attempt did not create an account. No existing
        // account's presence can turn that unused seed into a recovery owner.
        await _storage.delete(kPendingAccountMnemonicStorageKey);
        await _storage.delete(kGiftWalletSetupStartedStorageKey);
        return;
      }
    }

    final saved = await _storage.readString(_accountsKey);
    final savedUuids = {
      for (final item in saved == null ? const [] : jsonDecode(saved) as List)
        item['uuid'] as String,
    };
    final accounts = <AccountInfo>[];
    var recovered = false;
    for (final account in current.accounts) {
      final index = account.zip32AccountIndex ?? 0;
      final uuid = account.isHardware
          ? null
          : await rust_wallet.findSoftwareAccountForMnemonic(
              mnemonic: secret.encodeForStorage(),
              network: network,
              dbPath: dbPath,
              zip32AccountIndex: index,
            );
      if (uuid != account.uuid) {
        accounts.add(account);
        continue;
      }
      await _restoreAccountSecretIfMissing(
        uuid: uuid!,
        secret: secret,
        dbPath: dbPath,
        network: network,
        zip32AccountIndex: index,
        requireCurrentSession: requireCurrentSession,
      );
      accounts.add(
        index == 0 && !savedUuids.contains(uuid)
            ? account.copyWith(
                name: draft['name'] as String,
                profilePictureId: draft['profilePictureId'] as String,
                setupPending: draft['deferSetup'] == true,
                giftEducationPending: draft['deferSetup'] == true,
              )
            : account,
      );
      recovered = true;
    }
    if (!recovered) return;
    requireCurrentSession();
    await _saveAccounts(accounts);
    final activeUuid = deferredUuid != null && draft['completed'] != true
        ? deferredUuid
        : current.activeAccountUuid;
    if (activeUuid != null) {
      await _storage.writeString(_activeAccountKey, activeUuid);
    }
    requireCurrentSession();
    state = AsyncData(
      AccountState(
        accounts: accounts,
        activeAccountUuid: activeUuid,
        activeAddress: activeUuid == current.activeAccountUuid
            ? current.activeAddress
            : null,
      ),
    );
    await _storage.delete(kPendingAccountMnemonicStorageKey);
    await _storage.delete(kGiftWalletSetupStartedStorageKey);
    ref.read(accountSetupRecoveryGenerationProvider.notifier).completed();
  }

  Future<rust_wallet.SoftwareWalletImportDiscoveryResult>
  discoverAdditionalSoftwareAccounts({
    required String mnemonic,
    String bip39Passphrase = '',
    int? birthdayHeight,
  }) async {
    try {
      final dbPath = await _getDbPath();
      final endpoint = await ref
          .read(rpcEndpointFailoverProvider.notifier)
          .ensureReady();
      final accounts = state.value?.accounts ?? const <AccountInfo>[];
      final isFirstWalletAccount = accounts.isEmpty;
      final network = isFirstWalletAccount
          ? endpoint.networkName
          : await _getNetwork();

      return await rust_wallet.discoverSoftwareWalletImportAccounts(
        mnemonic: mnemonic,
        bip39Passphrase: bip39Passphrase,
        birthdayHeight: birthdayHeight != null
            ? BigInt.from(birthdayHeight)
            : null,
        network: network,
        dbPath: dbPath,
        lightwalletdUrl: endpoint.normalizedLightwalletdUrl,
        isFirstWalletAccount: isFirstWalletAccount,
      );
    } catch (e, st) {
      log('discoverAdditionalSoftwareAccounts: ERROR: $e\n$st');
      rethrow;
    }
  }

  Future<BigInt> previewSoftwareAccountTransparentBalance({
    required String mnemonic,
    String bip39Passphrase = '',
    required int accountIndex,
  }) async {
    try {
      final dbPath = await _getDbPath();
      final endpoint = await ref
          .read(rpcEndpointFailoverProvider.notifier)
          .ensureReady();
      final accounts = state.value?.accounts ?? const <AccountInfo>[];
      final isFirstWalletAccount = accounts.isEmpty;
      final network = isFirstWalletAccount
          ? endpoint.networkName
          : await _getNetwork();

      // An existing wallet's durable transparent policy gates the preview.
      return await rust_wallet.previewSoftwareAccountTransparentBalance(
        mnemonic: mnemonic,
        bip39Passphrase: bip39Passphrase,
        network: network,
        dbPath: dbPath,
        lightwalletdUrl: endpoint.normalizedLightwalletdUrl,
        zip32AccountIndex: accountIndex,
        isFirstWalletAccount: isFirstWalletAccount,
      );
    } catch (e, st) {
      log('previewSoftwareAccountTransparentBalance: ERROR: $e\n$st');
      rethrow;
    }
  }

  /// Switch active account.
  Future<void> switchAccount(String uuid) => ref
      .read(linuxKeyringCoordinatorProvider)
      .runMutation(() => _switchAccount(uuid));

  Future<void> _switchAccount(String uuid) async {
    if (ref.read(appSecurityProvider).requiresUnlock) return;
    final previousActiveUuid = state.value?.activeAccountUuid;
    if (previousActiveUuid != uuid) {
      _storage.invalidatePendingSecretOperations();
    }
    final sessionGeneration = _storage.sessionGeneration;
    if (previousActiveUuid != null && previousActiveUuid != uuid) {
      final guardedSubmission = ref
          .read(votingSubmissionGuardProvider.notifier)
          .guardForAccount(previousActiveUuid);
      if (guardedSubmission == null) {
        await _resetVotingProcessStateForAccount(previousActiveUuid);
      }
    }
    await _storage.writeString(_activeAccountKey, uuid);

    String? address;
    if (!_storage.enforcesSessionGeneration ||
        _hasCurrentUnlockedSession(sessionGeneration)) {
      try {
        final dbPath = await _getDbPath();
        final network = await _getNetwork();
        address = await rust_wallet.getUnifiedAddress(
          dbPath: dbPath,
          network: network,
          accountUuid: uuid,
        );
      } catch (e) {
        log('switchAccount: failed to get address: $e');
      }
    }

    if (_storage.enforcesSessionGeneration) {
      if (!ref.mounted) return;
      final current = state.value ?? const AccountState();
      if (!current.accounts.any((account) => account.uuid == uuid)) return;
      // The UUID write already succeeded. Keep that result while discarding
      // address data resolved for an earlier unlock session.
      state = AsyncData(
        AccountState(
          accounts: current.accounts,
          activeAccountUuid: uuid,
          activeAddress: _hasCurrentUnlockedSession(sessionGeneration)
              ? address
              : null,
        ),
      );
    } else {
      final prev = state.value ?? const AccountState();
      state = AsyncData(
        // copyWith would keep the previous account's address on lookup failure.
        AccountState(
          accounts: prev.accounts,
          activeAccountUuid: uuid,
          activeAddress: ref.read(appSecurityProvider).requiresUnlock
              ? null
              : address,
        ),
      );
    }

    log('switchAccount: switched to $uuid');
  }

  /// Rename an account.
  Future<void> renameAccount(String uuid, String newName) => ref
      .read(linuxKeyringCoordinatorProvider)
      .runMutation(() => _renameAccount(uuid, newName));

  Future<void> _renameAccount(String uuid, String newName) async {
    validateAccountName(newName);
    final normalizedName = normalizeAccountName(newName);
    final prev = state.value ?? const AccountState();
    AccountInfo rename(AccountInfo account) =>
        account.uuid == uuid ? account.copyWith(name: normalizedName) : account;
    final updated = prev.accounts.map(rename).toList();
    await _saveAccounts(updated);
    if (_storage.enforcesSessionGeneration && !ref.mounted) return;
    // A keyring wait can outlive a lock. Merge the saved metadata into the
    // current account snapshot without restoring its old address or accounts.
    final current = _storage.enforcesSessionGeneration
        ? state.value ?? const AccountState()
        : prev;
    state = AsyncData(
      current.copyWith(accounts: current.accounts.map(rename).toList()),
    );
    log('renameAccount: $uuid → $normalizedName');
  }

  /// Records an explicit confirmation that this account's phrase was saved.
  Future<void> markBackedUp(String uuid) => ref
      .read(linuxKeyringCoordinatorProvider)
      .runMutation(
        () => _updateAccountSetupMetadata(
          uuid,
          (account) => account.copyWith(
            setupPending: false,
            clearBackupReminderSnooze: true,
          ),
        ),
      );

  /// Hides the Home reminder temporarily without marking the backup complete.
  Future<void> snoozeBackupReminder(String uuid, {DateTime? now}) => ref
      .read(linuxKeyringCoordinatorProvider)
      .runMutation(
        () => _updateAccountSetupMetadata(uuid, (account) {
          if (!account.setupPending) {
            throw StateError('Account backup is already complete: $uuid');
          }
          final count = (account.backupReminderSnoozeCount + 1).clamp(1, 3);
          return account.copyWith(
            backupReminderSnoozeCount: count,
            backupReminderSnoozedUntilUtc: (now ?? DateTime.now()).toUtc().add(
              backupReminderDelayForCount(count),
            ),
          );
        }),
      );

  /// Completes only the deferred Zcash introduction, independently of backup.
  Future<void> markGiftEducationComplete(String uuid) => ref
      .read(linuxKeyringCoordinatorProvider)
      .runMutation(
        () => _updateAccountSetupMetadata(
          uuid,
          (account) => account.copyWith(giftEducationPending: false),
        ),
      );

  Future<void> _updateAccountSetupMetadata(
    String uuid,
    AccountInfo Function(AccountInfo) update,
  ) async {
    final previous = state.value ?? const AccountState();
    final target = previous.accounts
        .where((account) => account.uuid == uuid)
        .firstOrNull;
    if (target == null) throw StateError('Account not found: $uuid');
    final updated = update(target);
    AccountInfo merge(AccountInfo account) => account.uuid == uuid
        ? account.copyWith(
            setupPending: updated.setupPending,
            giftEducationPending: updated.giftEducationPending,
            backupReminderSnoozedUntilUtc:
                updated.backupReminderSnoozedUntilUtc,
            backupReminderSnoozeCount: updated.backupReminderSnoozeCount,
            clearBackupReminderSnooze:
                updated.backupReminderSnoozedUntilUtc == null,
          )
        : account;
    await _saveAccounts(previous.accounts.map(merge).toList());
    if (_storage.enforcesSessionGeneration && !ref.mounted) return;
    // A keyring wait can outlive a lock. Keep the current address and account set.
    final current = _storage.enforcesSessionGeneration
        ? state.value ?? const AccountState()
        : previous;
    state = AsyncData(
      current.copyWith(accounts: current.accounts.map(merge).toList()),
    );
  }

  /// Update an account profile picture.
  Future<void> updateProfilePicture(String uuid, String profilePictureId) => ref
      .read(linuxKeyringCoordinatorProvider)
      .runMutation(() => _updateProfilePicture(uuid, profilePictureId));

  Future<void> _updateProfilePicture(
    String uuid,
    String profilePictureId,
  ) async {
    final normalizedProfilePictureId = normalizeProfilePictureId(
      profilePictureId,
    );
    if (!isKnownProfilePictureId(profilePictureId)) {
      throw ArgumentError.value(
        profilePictureId,
        'profilePictureId',
        'Unknown profile picture id',
      );
    }

    final prev = state.value ?? const AccountState();
    AccountInfo updatePicture(AccountInfo account) => account.uuid == uuid
        ? account.copyWith(profilePictureId: normalizedProfilePictureId)
        : account;
    final updated = prev.accounts.map(updatePicture).toList();
    await _saveAccounts(updated);
    if (_storage.enforcesSessionGeneration && !ref.mounted) return;
    final current = _storage.enforcesSessionGeneration
        ? state.value ?? const AccountState()
        : prev;
    state = AsyncData(
      current.copyWith(accounts: current.accounts.map(updatePicture).toList()),
    );
    log('updateProfilePicture: $uuid → $normalizedProfilePictureId');
  }

  Future<void> recordLedgerConnection({
    required String uuid,
    required LedgerConnectionTransport transport,
    String? deviceId,
    String? deviceName,
    String? deviceModel,
  }) => ref.read(linuxKeyringCoordinatorProvider).runMutation(() async {
    final prev = state.value ?? const AccountState();
    final target = prev.accounts.where((account) => account.uuid == uuid);
    if (target.isEmpty || !target.single.isLedger) {
      throw ArgumentError.value(uuid, 'uuid', 'Unknown Ledger account UUID');
    }
    AccountInfo updateConnection(AccountInfo account) => account.uuid == uuid
        ? account.copyWith(
            ledgerLastTransport: transport,
            ledgerDeviceId: deviceId,
            ledgerDeviceName: deviceName,
            ledgerDeviceModel: deviceModel,
          )
        : account;
    final updated = prev.accounts.map(updateConnection).toList(growable: false);
    await _saveAccounts(updated);
    if (!ref.mounted) return;
    // This is a UI-state merge, independent of Linux secret-session policy.
    // A metadata write must not undo a lock or account switch on any platform.
    final current = state.value ?? const AccountState();
    state = AsyncData(
      current.copyWith(
        accounts: current.accounts
            .map(updateConnection)
            .toList(growable: false),
      ),
    );
    log('recordLedgerConnection: $uuid → ${transport.name}');
  });

  /// Remove an account from the wallet.
  ///
  /// Destructive account changes are blocked while any vote submission is in
  /// progress. Once removal is allowed, in-flight voting background work is
  /// quiesced and drained so it cannot keep reading or writing this account's
  /// records or secure storage. Process-local voting state is then cleared
  /// before the wallet delete. Durable voting rows, hotkeys, and other
  /// account-scoped sidecars are cleared after the wallet account is deleted.
  ///
  /// [confirmedUnsharedGiftCardCount] is the unshared Gift Card count the user
  /// was warned about; null skips the post-drain recheck.
  Future<void> removeAccount(
    String uuid, {
    int? confirmedUnsharedGiftCardCount,
  }) => ref
      .read(linuxKeyringCoordinatorProvider)
      .runMutation(
        () => _removeAccount(
          uuid,
          confirmedUnsharedGiftCardCount: confirmedUnsharedGiftCardCount,
        ),
      );

  /// Refuses when Gift Cards were funded after the user confirmed, e.g. by a
  /// signed Ledger operation that finished while deletion drained its work.
  Future<void> _throwIfUnsharedGiftCardsIncreased(
    Iterable<String> accountUuids,
    int? confirmedCount,
  ) async {
    if (confirmedCount == null) return;
    final int count;
    try {
      final records = await ref.read(paymentLinkRecoveryStoreProvider).load();
      count = accountUuids.fold(
        0,
        (sum, uuid) =>
            sum +
            countUnsharedFundedPaymentLinks(records, sourceAccountUuid: uuid),
      );
    } catch (e, st) {
      // A card may have been funded during the drain; reconfirm without a
      // count rather than proceed silently.
      log('unshared gift card recheck failed: $e\n$st');
      throw UnsharedGiftCardsChangedException(confirmedCount: confirmedCount);
    }
    if (count > confirmedCount) {
      throw UnsharedGiftCardsChangedException(
        confirmedCount: confirmedCount,
        count: count,
      );
    }
  }

  Future<void> _removeAccount(
    String uuid, {
    int? confirmedUnsharedGiftCardCount,
  }) async {
    ref.read(votingSubmissionGuardProvider.notifier).throwIfActive();
    final prev = state.value ?? const AccountState();
    final targetIndex = prev.accounts.indexWhere((a) => a.uuid == uuid);
    if (targetIndex < 0) {
      throw ArgumentError.value(uuid, 'uuid', 'Unknown account UUID');
    }

    final claimLifecycle = ref.read(paymentLinkClaimLifecycleRegistryProvider);
    final giftTracking = ref.read(giftCardTrackingLifecycleProvider);
    final shareTracking = ref.read(votingShareTrackingRegistryProvider);
    final ledgerLifecycle = ref.read(ledgerOperationLifecycleProvider);
    final quantumLifecycle = ref.read(quantumSafeOperationLifecycleProvider);
    final publicLoads = ref.read(publicDetailsLoadsProvider);
    final balanceCache = ref.read(walletBalanceCacheProvider);
    final cacheDrained = balanceCache.suspendAndDrain();
    try {
      await cacheDrained;
      await quantumLifecycle.quiesceAndDrain();
      await ledgerLifecycle.quiesceAndDrain();
      await publicLoads.quiesceAndDrain();
      _storage.invalidatePendingSecretOperations();
      // Gift Card claims first, and before the in-flight count below: that
      // count is a one-shot read, and a claim that enters `submitting` right
      // after it returned zero would revalidate its destination against an
      // account this method is still several awaits away from deleting — and
      // then broadcast to an address the wallet can no longer recover. Pausing
      // new claims and draining the running ones here means a claim already
      // under way finishes first, and the count then sees it and refuses the
      // deletion. The pause holds until the wallet rows are gone.
      await giftTracking.quiesceAndDrain();
      await claimLifecycle.quiesceAndDrain();
      await shareTracking.quiesceAndDrain(accountUuid: uuid);
      await _throwIfUnsharedGiftCardsIncreased([
        uuid,
      ], confirmedUnsharedGiftCardCount);
      await _removeAccountWithShareTrackingStopped(uuid);
    } finally {
      balanceCache.resume();
      ledgerLifecycle.resume();
      quantumLifecycle.resume();
      publicLoads.resume();
      claimLifecycle.resume();
      giftTracking.resume();
      shareTracking.resume(accountUuid: uuid);
      shareTracking.requestRestore();
    }
  }

  Future<void> _removeAccountWithShareTrackingStopped(String uuid) async {
    final prev = state.value ?? const AccountState();
    final targetIndex = prev.accounts.indexWhere((a) => a.uuid == uuid);
    if (targetIndex < 0) {
      throw ArgumentError.value(uuid, 'uuid', 'Unknown account UUID');
    }

    final target = prev.accounts[targetIndex];
    final receivingGiftCardCount = await ref
        .read(paymentLinkReceivedStoreProvider)
        .countReceivingForAccount(uuid);
    if (receivingGiftCardCount > 0) {
      throw PaymentLinkInFlightClaimsException(
        destinationAccountUuid: uuid,
        count: receivingGiftCardCount,
      );
    }
    final remaining = [
      for (final account in prev.accounts)
        if (account.uuid != uuid) account,
    ];
    final dbPath = await _getDbPath();
    final network = await _getNetwork();
    final migrationRevocation = await IronwoodMigrationOperationRegistry
        .instance
        .revokeAndWait(network: network, accountUuid: uuid);
    final migrationLifecycle = IronwoodMigrationBackgroundLifecycle.instance;
    final migrationQuiescenceManagedByCaller =
        migrationLifecycle.isQuiescenceManagedByCaller;
    try {
      if (!migrationQuiescenceManagedByCaller) {
        await migrationLifecycle.quiesce();
      }
      await _resetVotingProcessStateForAccount(uuid, dbPath: dbPath);
      await migrationLifecycle.revokeAccount(
        network: network,
        accountUuid: uuid,
      );
      final rustDeleteWatch = Stopwatch()..start();
      await rust_wallet.deleteAccount(
        dbPath: dbPath,
        network: network,
        accountUuid: uuid,
      );
      migrationRevocation.commit();
      log(
        'removeAccount: rust delete complete in '
        '${rustDeleteWatch.elapsedMilliseconds}ms uuid=$uuid',
      );
    } catch (_) {
      migrationRevocation.rollback();
      if (!migrationQuiescenceManagedByCaller) {
        try {
          await migrationLifecycle.resumeAfterFailedMutation();
        } catch (e, st) {
          log(
            'removeAccount: failed to resume migration after keeping '
            '$uuid: $e\n$st',
          );
        }
      }
      rethrow;
    }
    try {
      await Nu9PreparationDismissal(network, uuid).clear();
    } catch (_) {
      log('removeAccount: failed to clear NU9 reminder preference');
    }
    try {
      await _deleteDurableVotingStateForAccount(uuid, dbPath: dbPath);
    } catch (e, st) {
      log(
        'removeAccount: failed to delete durable voting state for '
        '$uuid after wallet deletion: $e\n$st',
      );
    }
    try {
      await _storage.deleteAccountMnemonic(uuid);
    } catch (e, st) {
      log('removeAccount: failed to delete mnemonic for $uuid: $e\n$st');
    }
    try {
      await ref
          .read(swapActivityStoreProvider)
          .deleteForAccount(accountUuid: uuid);
    } catch (_) {}
    try {
      await ref
          .read(sendRecentRecipientStoreProvider)
          .deleteForAccount(accountUuid: uuid);
    } catch (e, st) {
      log('removeAccount: failed to delete send recents for $uuid: $e\n$st');
    }
    // Only after the Rust delete, which also drops this account's Ledger
    // outbox: a checkpointed draft must never lose its secret while its
    // signed transaction can still be broadcast.
    try {
      await ref
          .read(paymentLinkRecoveryStoreProvider)
          .removeUnsubmittedDraftsForAccount(uuid);
    } catch (e, st) {
      log('removeAccount: failed to drop Gift Card drafts for $uuid: $e\n$st');
    }
    try {
      await _storage.deleteVotingHotkeysForAccount(uuid);
    } catch (e, st) {
      log('removeAccount: failed to delete voting hotkeys for $uuid: $e\n$st');
    }
    try {
      await ref.read(votingDraftPersistenceProvider).deleteForAccount(uuid);
    } catch (e, st) {
      log('removeAccount: failed to delete voting drafts for $uuid: $e\n$st');
    }
    try {
      await ref.read(votingHomeCacheProvider.notifier).removeAccount(uuid);
    } catch (e, st) {
      log(
        'removeAccount: failed to delete voting Home cache for $uuid: $e\n$st',
      );
    }
    try {
      await VotingFileCache(
        directory: () async => Directory('$dbPath.voting-cache'),
      ).removeAccount(uuid);
    } catch (e, st) {
      log(
        'removeAccount: failed to delete voting note cache for $uuid: $e\n$st',
      );
    }

    final updated = [
      for (var i = 0; i < remaining.length; i++)
        remaining[i].copyWith(order: i),
    ];
    final nextActiveUuid = _nextActiveAccountUuid(
      previousState: prev,
      removedAccount: target,
      remainingAccounts: updated,
    );
    final nextActiveAddress = await _nextActiveAddress(
      prev,
      nextActiveUuid,
      dbPath,
      network,
    );

    await _saveAccounts(updated);
    if (nextActiveUuid == null) {
      await _storage.delete(_activeAccountKey);
    } else {
      await _storage.writeString(_activeAccountKey, nextActiveUuid);
    }

    ref.read(accountInitializationProvider.notifier).remove(uuid);
    state = AsyncData(
      AccountState(
        accounts: updated,
        activeAccountUuid: nextActiveUuid,
        activeAddress: nextActiveAddress,
      ),
    );
    if (!migrationQuiescenceManagedByCaller) {
      try {
        await migrationLifecycle.resumeAfterMutation();
      } catch (e, st) {
        log(
          'removeAccount: failed to resume migration for remaining '
          'accounts: $e\n$st',
        );
      }
    }
    log('removeAccount: $uuid');
  }

  /// Delete all wallet data (DB + keychain). Caller must stop sync first.
  ///
  /// In-flight Gift Card claims and voting background work are quiesced and
  /// drained first so they cannot keep reading or writing wallet records or
  /// secure storage during the wipe. This also clears voting state held in
  /// this process for every account before the wallet DB and voting sidecar DB
  /// are deleted. While the wallet is unlocked, a claim still in flight after
  /// that drain refuses the reset outright with
  /// [WalletResetInFlightGiftCardClaimsException], the way [removeAccount]
  /// refuses a deletion, rather than wiping the wallet the claim just paid
  /// into. A locked wallet does not refuse — see the comment on that check.
  ///
  /// Migration work must first stop without deleting its credential. After
  /// that fail-closed preflight, the wipe is best-effort: deletion steps remain
  /// retryable and the first error is rethrown after all safe cleanup attempts.
  ///
  /// Once the durable wallet data is gone, the Tor route is returned to Direct
  /// and its on-disk state is cleared too — see [clearTorPrivacyStateForReset].
  ///
  /// [confirmedUnsharedGiftCardCount] works as in [removeAccount], summed over
  /// every account.
  Future<void> resetWallet({int? confirmedUnsharedGiftCardCount}) => ref
      .read(linuxKeyringCoordinatorProvider)
      .runMutation(
        () => _resetWallet(
          confirmedUnsharedGiftCardCount: confirmedUnsharedGiftCardCount,
        ),
      );

  Future<void> _resetWallet({int? confirmedUnsharedGiftCardCount}) async {
    ref.read(votingSubmissionGuardProvider.notifier).throwIfActive();

    final claimLifecycle = ref.read(paymentLinkClaimLifecycleRegistryProvider);
    final giftTracking = ref.read(giftCardTrackingLifecycleProvider);
    final shareTracking = ref.read(votingShareTrackingRegistryProvider);
    final ledgerLifecycle = ref.read(ledgerOperationLifecycleProvider);
    final quantumLifecycle = ref.read(quantumSafeOperationLifecycleProvider);
    final publicLoads = ref.read(publicDetailsLoadsProvider);
    final balanceCache = ref.read(walletBalanceCacheProvider);
    var restoreAfterFailure = false;
    var resumeClaimLifecycle = false;
    var resetCompleted = false;
    final automaticEndpoints = ref.read(rpcEndpointFailoverProvider.notifier);
    automaticEndpoints.pauseAutomaticSelection();
    try {
      final cacheDrained = balanceCache.suspendAndDrain();
      await cacheDrained;
      await quantumLifecycle.quiesceAndDrain();
      await ledgerLifecycle.quiesceAndDrain();
      await publicLoads.quiesceAndDrain();
      _storage.invalidatePendingSecretOperations();
      await giftTracking.quiesceAndDrain();
      await claimLifecycle.quiesceAndDrain();
      await shareTracking.quiesceAndDrain();
      await _throwIfUnsharedGiftCardsIncreased([
        for (final account in state.value?.accounts ?? const <AccountInfo>[])
          account.uuid,
      ], confirmedUnsharedGiftCardCount);
      await _resetWalletWithShareTrackingStopped();
      resetCompleted = true;
      resumeClaimLifecycle = true;
    } catch (error) {
      restoreAfterFailure = error is! WalletResetException || !error.dbDeleted;
      resumeClaimLifecycle = restoreAfterFailure;
      rethrow;
    } finally {
      balanceCache.resume();
      ledgerLifecycle.resume();
      quantumLifecycle.resume();
      publicLoads.resume();
      if (resumeClaimLifecycle) claimLifecycle.resume();
      // Release only after all destructive work has finished. New onboarding
      // reuses this registry; stale registrations re-read the now-empty store.
      if (resetCompleted || restoreAfterFailure) giftTracking.resume();
      shareTracking.resume();
      automaticEndpoints.resumeAutomaticSelection();
      if (restoreAfterFailure) shareTracking.requestRestore();
    }
  }

  Future<void> _resetWalletWithShareTrackingStopped() async {
    // Only an unlocked wallet refuses. A claim advances only while unlocked --
    // PaymentLinkClaimCoordinator pauses on `requiresUnlock` -- so on the
    // locked recovery path (`/lost-password`, the forgot-passcode sheet) a
    // record frozen in `receiving` would never clear and the refusal would
    // never lift, trapping a user whose only remaining way into the wallet is
    // this reset. Those surfaces show
    // the walletResetGiftCardWarning copy and let the reset through:
    // one in-flight claim is worth less than the whole wallet.
    if (!ref.read(appSecurityProvider).requiresUnlock) {
      // Read after the drain, not before, for the reason spelled out in
      // [removeAccount]: a one-shot count taken first can read zero and then
      // be overtaken by a claim entering `submitting`. Draining first settles
      // the running submissions, and a settled claim sits in `receiving` until
      // it confirms -- which `isClaimInFlight` still counts -- so the refusal
      // sees it. Every account is about to go, so any in-flight claim counts,
      // including one whose destination account is not yet written.
      final inFlightClaimCount = await ref
          .read(paymentLinkReceivedStoreProvider)
          .countClaimsInFlight();
      if (inFlightClaimCount > 0) {
        throw WalletResetInFlightGiftCardClaimsException(
          count: inFlightClaimCount,
        );
      }
    }

    Object? firstError;
    StackTrace? firstStackTrace;
    void recordError(String step, Object e, StackTrace st) {
      log('resetWallet: $step failed: $e\n$st');
      firstError ??= e;
      firstStackTrace ??= st;
    }

    // Resolve the DB path before touching anything. Secure storage holds the
    // randomized wallet DB name, so if this lookup fails we must abort with
    // NOTHING deleted: wiping storage now would orphan the still-existing DB
    // file (a retry would generate a fresh name and never find the old one).
    final dbPath = await _getDbPath();
    final network = await _getNetwork();
    final migrationRevocations = <IronwoodMigrationAccountRevocation>[];
    final migrationLifecycle = IronwoodMigrationBackgroundLifecycle.instance;
    final migrationQuiescenceManagedByCaller =
        migrationLifecycle.isQuiescenceManagedByCaller;
    Future<void> rollbackMigrationPreflight() async {
      for (final revocation in migrationRevocations) {
        revocation.rollback();
      }
      if (migrationQuiescenceManagedByCaller) return;
      try {
        await migrationLifecycle.resumeAfterFailedMutation();
      } catch (e, st) {
        log('resetWallet: failed to resume retained migration: $e\n$st');
      }
    }

    try {
      for (final account in state.value?.accounts ?? const <AccountInfo>[]) {
        migrationRevocations.add(
          await IronwoodMigrationOperationRegistry.instance.revokeAndWait(
            network: network,
            accountUuid: account.uuid,
          ),
        );
      }
    } catch (_) {
      for (final revocation in migrationRevocations) {
        revocation.rollback();
      }
      rethrow;
    }

    // Stop native work before changing the DB. The signed outbox is revoked
    // below before the destructive step is allowed to begin.
    try {
      if (!migrationQuiescenceManagedByCaller) {
        await migrationLifecycle.quiesce();
      }
    } catch (_) {
      await rollbackMigrationPreflight();
      rethrow;
    }

    // Full reset bypasses Rust's per-account delete path, so explicitly drop
    // any unsigned or partially proved Keystone migration requests first.
    try {
      await rust_sync.discardAllKeystoneMigrationRequests();
    } catch (_) {
      await rollbackMigrationPreflight();
      rethrow;
    }

    // A signed outbox transaction must not survive deletion of the wallet DB.
    // Revoke native work first so a failed cleanup leaves the wallet intact.
    try {
      await migrationLifecycle.revokeAll();
    } catch (_) {
      await rollbackMigrationPreflight();
      rethrow;
    }

    // Best-effort internally; tolerates per-account failures.
    for (final account in state.value?.accounts ?? const <AccountInfo>[]) {
      await _resetVotingProcessStateForAccount(account.uuid, dbPath: dbPath);
    }

    // Cancel selection and drain its cache writes before destroying wallet state.
    await ref
        .read(rpcEndpointFailoverProvider.notifier)
        .clearAutomaticSelectionCache();

    var dbDeleted = false;
    try {
      await _deleteExistingDb(dbPath);
      dbDeleted = true;
      for (final revocation in migrationRevocations) {
        revocation.commit();
      }
    } catch (e, st) {
      await rollbackMigrationPreflight();
      recordError(
        'wallet db deletion', // l10n-ignore: log label
        e,
        st,
      ); // l10n-ignore: log label or persisted default name
    }
    // Only wipe secure storage once the DB file is confirmed gone: the wipe
    // destroys the stored DB name, which is the only way a retry can target
    // the original DB file. After a successful DB delete the wipe stays
    // retryable (deleteAll is idempotent and a regenerated DB name only
    // no-ops the next, already-satisfied DB delete).
    if (dbDeleted) {
      try {
        await rust_wallet.evictWalletSummaryCache(dbPath: dbPath);
      } catch (e, st) {
        // The durable reset already succeeded. Cache cleanup is best-effort
        // and must not prevent the secure-storage wipe from completing.
        log('resetWallet: failed to evict wallet summary cache: $e\n$st');
      }
      try {
        await clearPaymentLinkClaimWalletsForReset();
      } catch (e, st) {
        // Finish the remaining safe cleanup, but do not report a complete
        // reset while a privacy-sensitive claim database remains.
        recordError(
          'payment-link claim db cleanup', // l10n-ignore: log label
          e,
          st,
        ); // l10n-ignore: log label or persisted default name
      }
      try {
        await deleteGiftCardTrackingDirectories();
      } catch (e, st) {
        recordError(
          'gift-card observer db cleanup', // l10n-ignore: log label
          e,
          st,
        ); // l10n-ignore: log label or persisted default name
      }
      try {
        // The wallet's own companions went with it. No wallet is current
        // now, so any left by an earlier one go too.
        await deleteOrphanCompanionDirectories(null);
      } catch (e, st) {
        recordError(
          'transparent recovery companion cleanup', // l10n-ignore: log label
          e,
          st,
        ); // l10n-ignore: log label or persisted default name
      }
      try {
        ref.read(votingHomeCacheProvider.notifier).clearForReset();
        await clearVotingCachesForReset();
      } catch (e, st) {
        recordError(
          'voting cache wipe', // l10n-ignore: log label
          e,
          st,
        ); // l10n-ignore: log label or persisted default name
      }
      await ref.read(appPasswordInputSourceProvider).clear();
      // Through the swap activity store, so a swap save still in flight cannot
      // write a deleted account's activity back after the wipe.
      for (final account in state.value?.accounts ?? const <AccountInfo>[]) {
        try {
          await ref
              .read(swapActivityStoreProvider)
              .deleteForAccount(accountUuid: account.uuid);
        } catch (e, st) {
          log('resetWallet: failed to delete swap activity: $e\n$st');
        }
      }
      try {
        final preferences = ref.read(hideBalanceOnUnlockProvider.notifier);
        await ref
            .read(addressBookProvider.notifier)
            .clearForWalletReset(
              () => preferences.clearForWalletReset(_storage.deleteAll),
            );
      } catch (e, st) {
        recordError(
          'secure storage wipe', // l10n-ignore: log label
          e,
          st,
        ); // l10n-ignore: log label or persisted default name
      }
      // The saved Private queries choice is install-scoped and survives this
      // wipe. After the reset succeeds, its runtime is reapplied below and the
      // deleted wallet's pending transition is cleared. The
      // Tor route preference below is the opposite case — it is removed as
      // anti-forensics, because it is durable evidence of Tor use.
      final privacyRuntime = ref.read(networkPrivacyRuntimeProvider);
      final directRequests = ref.read(networkPrivacyDirectRequestGateProvider);
      try {
        await Nu9PreparationDismissal.clearAll();
      } catch (_) {
        log('resetWallet: failed to clear NU9 reminder preferences');
      }
      await clearTorPrivacyStateForReset(
        switchRouteToDirect: () async {
          await privacyRuntime.configure(enabled: false);
          // Fail-closed routing blocks direct requests for the rest of the
          // session, and the wallet this route belonged to no longer exists.
          directRequests.allow();
          // Onboarding can reach the network setting again, so the published
          // route has to match the one Rust is now on. Going through
          // setTorEnabled instead would restart sync in the middle of the wipe.
          ref.read(networkPrivacyProvider.notifier).markRouteDirectAfterReset();
        },
      );
    }

    final error = firstError;
    if (error != null) {
      Error.throwWithStackTrace(
        WalletResetException(cause: error, dbDeleted: dbDeleted),
        firstStackTrace ?? StackTrace.current,
      );
    }
    try {
      await ref.read(enhancePirProvider.notifier).restoreAfterWalletReset();
      ref.read(pqDiscoveryProvider.notifier).clearAfterWalletReset();
    } catch (e, st) {
      // The database is gone, but onboarding must wait until the old wallet's
      // runtime policy is replaced by the saved choice. A retry can finish it.
      Error.throwWithStackTrace(
        WalletResetException(cause: e, dbDeleted: dbDeleted),
        st,
      );
    }
    try {
      await ref
          .read(homeAnnouncementHistoryProvider.notifier)
          .excludeAfterWalletReset();
    } catch (e) {
      log('resetWallet: failed to exclude the current announcement: $e');
    }
    // Clear the account state BEFORE flipping security back to locked: the
    // router derives requiresUnlock from hasWallet && !isUnlocked, so the
    // reverse order bounces a locked-start session to /unlock mid-uninstall
    // (the /settings/uninstall exemption only covers the no-wallet branch).
    ref.read(accountInitializationProvider.notifier).clear();
    state = const AsyncData(AccountState());
    try {
      ref.read(appSecurityProvider.notifier).reset();
    } catch (e, st) {
      log('resetWallet: app security reset failed: $e\n$st');
    }
    if (!migrationQuiescenceManagedByCaller) {
      try {
        await migrationLifecycle.resumeAfterMutation();
      } catch (e, st) {
        log('resetWallet: failed to leave migration quiescence: $e\n$st');
      }
    }
    log('resetWallet: all data cleared');
  }

  void clearSensitiveStateForLock() {
    final prev = state.value ?? const AccountState();
    final activeAccountUuid = prev.activeAccountUuid;
    if (activeAccountUuid != null) {
      _resetVotingStateWhenIdle(activeAccountUuid);
    }
    state = AsyncData(
      AccountState(
        accounts: prev.accounts,
        activeAccountUuid: prev.activeAccountUuid,
      ),
    );
    log('AccountNotifier: cleared in-memory address state for lock');
  }

  ProviderSubscription<bool>? _pendingVotingReset;

  void _resetVotingStateWhenIdle(String accountUuid) {
    _pendingVotingReset?.close();
    _pendingVotingReset = null;
    final guarded = votingSubmissionGuardProvider.select(
      (guards) => guards.any((guard) => guard.accountUuid == accountUuid),
    );
    if (!ref.read(guarded)) {
      unawaited(_resetVotingProcessStateForAccount(accountUuid));
      return;
    }

    // Never clear a new unlocked session's caches on a late completion.
    _pendingVotingReset = ref.listen<bool>(guarded, (_, active) {
      if (active) return;
      _pendingVotingReset?.close();
      _pendingVotingReset = null;
      if (!ref.read(appSecurityProvider).requiresUnlock) return;
      unawaited(
        _resetVotingProcessStateForAccount(
          accountUuid,
          stillPending: () =>
              ref.mounted &&
              ref.read(appSecurityProvider).requiresUnlock &&
              !ref.read(guarded),
        ),
      );
    });
  }

  /// Clear process-local voting caches scoped to an account.
  ///
  /// This is best-effort cleanup for lifecycle boundaries where account-scoped
  /// Rust state must not outlive the account/session. Failures are logged and do
  /// not block wallet/account mutations.
  Future<void> _resetVotingProcessStateForAccount(
    String accountUuid, {
    String? dbPath,
    bool Function()? stillPending,
  }) async {
    try {
      final path = dbPath ?? await _getDbPath();
      if (stillPending != null && !stillPending()) return;
      await rust_voting.resetVotingSessionState(
        dbPath: path,
        accountUuid: accountUuid,
        roundId: null,
      );
      log('AccountNotifier: reset voting process state for $accountUuid');
    } catch (e, st) {
      log(
        'AccountNotifier: failed to reset voting process state for '
        '$accountUuid: $e\n$st',
      );
    }
  }

  /// Delete durable voting sidecar rows scoped to an account.
  ///
  /// This runs only after the wallet account delete succeeds. The caller decides
  /// whether a cleanup failure should abort the broader lifecycle.
  Future<void> _deleteDurableVotingStateForAccount(
    String accountUuid, {
    required String dbPath,
  }) async {
    final deletedRounds = await rust_voting.deleteVotingAccountState(
      dbPath: dbPath,
      accountUuid: accountUuid,
    );
    log(
      'AccountNotifier: deleted durable voting state for '
      '$accountUuid rounds=$deletedRounds',
    );
  }

  Future<void> restoreAfterUnlock() async {
    try {
      await recoverPendingAccountMnemonic();
    } catch (e) {
      log('restoreAfterUnlock: pending passphrase recovery failed: $e');
      if (ref.mounted) {
        ref.read(appSecurityProvider.notifier).lock();
        clearSensitiveStateForLock();
      } else {
        _storage.clearSessionPassword();
      }
      // The existing unlock screen shows a retry error. Never open Home while
      // the account's required recovery writes or secret validation failed.
      rethrow;
    }
    final sessionGeneration = _storage.sessionGeneration;
    final prev = state.value ?? const AccountState();
    final accountUuid = prev.activeAccountUuid;
    if (accountUuid == null) return;

    String? address;
    try {
      final dbPath = await _getDbPath();
      final network = await _getNetwork();
      if (_storage.enforcesSessionGeneration &&
          !_hasCurrentUnlockedSession(sessionGeneration)) {
        return;
      }
      address = await rust_wallet.getUnifiedAddress(
        dbPath: dbPath,
        network: network,
        accountUuid: accountUuid,
      );
    } catch (e) {
      log('restoreAfterUnlock: failed to get address: $e');
    }

    final AccountState current;
    if (_storage.enforcesSessionGeneration) {
      if (!_hasCurrentUnlockedSession(sessionGeneration)) return;
      current = state.value ?? const AccountState();
      if (current.activeAccountUuid != accountUuid ||
          !current.accounts.any((account) => account.uuid == accountUuid)) {
        return;
      }
    } else {
      current = prev;
    }
    state = AsyncData(
      AccountState(
        accounts: current.accounts,
        activeAccountUuid: current.activeAccountUuid,
        activeAddress: address,
      ),
    );
  }

  bool _hasCurrentUnlockedSession(int generation) =>
      ref.mounted &&
      _storage.isSessionGenerationCurrent(generation) &&
      _storage.hasSessionPassword;

  /// Read-only connection preflight. Native identity, not display metadata,
  /// finds any account that import would reject by UFVK. Import still checks races.
  Future<rust_vault.VaultAccountMatch?> findExistingVaultAccount({
    required Uint8List canonicalBytes,
    required String walletNetwork,
  }) async {
    final network = await _getNetwork();
    _requireVaultAccountNetwork(walletNetwork, network);
    if ((state.value?.accounts ?? const <AccountInfo>[]).isEmpty) {
      // First-wallet setup has no database yet. The scan/import boundaries
      // still validate the full canonical account before creating anything.
      final checked = await rust_vault.validateVaultAccountExport(
        canonicalBytes: canonicalBytes,
        walletNetwork: network,
      );
      checked.canonicalBytes.fillRange(0, checked.canonicalBytes.length, 0);
      _requireVaultAccountNetwork(walletNetwork, await _getNetwork());
      return null;
    }
    final dbPath = await _getDbPath();
    final existing = await rust_vault.findExistingVaultAccount(
      dbPath: dbPath,
      walletNetwork: network,
      canonicalBytes: canonicalBytes,
    );
    _requireVaultAccountNetwork(walletNetwork, await _getNetwork());
    return existing;
  }

  /// What the QR's Quantum-Safe keys mean for the account Vizor already has for
  /// it: `add`, `same`, `different`, or `none` when there is nothing to add.
  Future<String> vaultQuantumSafeKeysStatus({
    required Uint8List canonicalBytes,
    required String walletNetwork,
  }) async {
    final network = await _getNetwork();
    _requireVaultAccountNetwork(walletNetwork, network);
    final status = await rust_vault.vaultAccountQuantumSafeKeys(
      dbPath: await _getDbPath(),
      walletNetwork: network,
      canonicalBytes: canonicalBytes,
    );
    _requireVaultAccountNetwork(walletNetwork, await _getNetwork());
    return status;
  }

  /// Adds the QR's Quantum-Safe keys to the account Vizor has for it and returns
  /// that account. Stored keys are never replaced.
  Future<String> addVaultQuantumSafeKeys({
    required String accountUuid,
    required Uint8List canonicalBytes,
    required String walletNetwork,
  }) async {
    final network = await _getNetwork();
    _requireVaultAccountNetwork(walletNetwork, network);
    return rust_vault.addVaultAccountQuantumSafeKeys(
      accountUuid: accountUuid,
      dbPath: await _getDbPath(),
      walletNetwork: network,
      canonicalBytes: canonicalBytes,
    );
  }

  /// Canonical native validation precedes any journal or account mutation.
  Future<void> importVaultAccount({
    required String name,
    required Uint8List canonicalBytes,
    required String walletNetwork,
    required int birthdayHeight,
    String profilePictureId = kDefaultProfilePictureId,
  }) async {
    final bytes = Uint8List.fromList(canonicalBytes);
    try {
      await ref
          .read(linuxKeyringCoordinatorProvider)
          .runMutation(
            () => _importVaultAccount(
              name: name,
              canonicalBytes: bytes,
              walletNetwork: walletNetwork,
              birthdayHeight: birthdayHeight,
              profilePictureId: profilePictureId,
            ),
          );
    } finally {
      bytes.fillRange(0, bytes.length, 0);
    }
  }

  Future<void> _importVaultAccount({
    required String name,
    required Uint8List canonicalBytes,
    required String walletNetwork,
    required int birthdayHeight,
    required String profilePictureId,
  }) async {
    Uint8List? validatedBytes;
    String? firstWalletDbPath;
    String? firstWalletNetwork;
    try {
      final accountName = normalizeAccountName(name);
      validateAccountName(accountName);
      if (!isKnownProfilePictureId(profilePictureId)) {
        throw ArgumentError('Unknown profile picture id');
      }
      if (birthdayHeight < 1 || birthdayHeight > 0xffffffff) {
        throw ArgumentError('Wallet birthday height is invalid.');
      }
      final picture = normalizeProfilePictureId(profilePictureId);
      final prev = state.value ?? const AccountState();
      final network = await _getNetwork();
      _requireVaultAccountNetwork(walletNetwork, network);
      final checked = await rust_vault.validateVaultAccountExport(
        canonicalBytes: canonicalBytes,
        walletNetwork: network,
      );
      validatedBytes = checked.canonicalBytes;
      final dbPath = await _getDbPath();
      _requireVaultAccountNetwork(walletNetwork, await _getNetwork());
      if (prev.accounts.isEmpty) {
        await _assertFirstWalletDbIsEmpty(dbPath, network);
        _requireVaultAccountNetwork(walletNetwork, await _getNetwork());
        await _storage.writeString(_networkKey, network);
        await _recordPendingHardwareSetup(
          network: network,
          name: accountName,
          profilePictureId: picture,
          ufvk: checked.ufvk,
          zip32AccountIndex: checked.accountIndex,
          birthdayHeight: birthdayHeight,
          hardwareSignerKind: HardwareSignerKind.vault,
          seedFingerprint: checked.seedFingerprint,
        );
        firstWalletDbPath = dbPath;
        firstWalletNetwork = network;
      }
      final result = await rust_vault.importVaultAccount(
        dbPath: dbPath,
        walletNetwork: network,
        name: accountName,
        canonicalBytes: checked.canonicalBytes,
        birthdayHeight: BigInt.from(birthdayHeight),
      );
      final nativeAccounts = await rust_wallet.listAccounts(
        dbPath: dbPath,
        network: network,
      );
      final imported = nativeAccounts.singleWhere(
        (account) => account.uuid == result.accountUuid,
      );
      if (imported.hardwareSignerKind != 'vault' ||
          imported.zip32AccountIndex != checked.accountIndex) {
        throw StateError('Vault account identity does not match.');
      }
      final created = AccountInfo(
        uuid: result.accountUuid,
        name: accountName,
        order: prev.accounts.length,
        isHardware: true,
        hardwareSignerKind: HardwareSignerKind.vault,
        birthdayHeight: birthdayHeight,
        zip32AccountIndex: checked.accountIndex,
        profilePictureId: picture,
      );
      if (!_storage.hasSessionPassword) {
        throw const SecureStorageSessionChangedException();
      }
      final generation = _storage.authenticationGeneration;
      final identityMatches = await rust_vault.vaultAccountIdentityMatches(
        dbPath: dbPath,
        walletNetwork: network,
        accountUuid: result.accountUuid,
        accountIndex: checked.accountIndex,
        ufvk: checked.ufvk,
        seedFingerprint: checked.seedFingerprint,
      );
      _requireVaultAccountNetwork(walletNetwork, await _getNetwork());
      if (!_storage.hasSessionPassword ||
          !_storage.isAuthenticationGenerationCurrent(generation)) {
        throw const SecureStorageSessionChangedException();
      }
      if (!identityMatches) {
        throw StateError('Vault account identity does not match.');
      }
      final updated = [...prev.accounts, created];
      await _saveAccounts(updated);
      await _storage.writeString(_activeAccountKey, result.accountUuid);
      _registerInitialAccounts([
        result.accountUuid,
      ], AccountInitializationKind.restored);
      state = AsyncData(
        AccountState(
          accounts: updated,
          activeAccountUuid: result.accountUuid,
          activeAddress: result.unifiedAddress,
        ),
      );
      if (firstWalletDbPath != null) await _clearPendingAccountSetup();
    } catch (error, stack) {
      if (firstWalletDbPath != null) {
        await _preservePartialFirstWalletSetup(
          firstWalletDbPath,
          firstWalletNetwork!,
          error,
          stack,
        );
      }
      rethrow;
    } finally {
      validatedBytes?.fillRange(0, validatedBytes.length, 0);
    }
  }

  void _requireVaultAccountNetwork(String scanned, String stored) {
    if (!supportsVaultWalletNetwork(scanned) ||
        stored != scanned ||
        ref.read(rpcEndpointProvider).networkName != scanned) {
      throw StateError(
        'The network changed. Scan the account QR on Vizor Vault again.',
      );
    }
  }

  void updateActiveAddressForAccount(String accountUuid, String address) {
    final prev = state.value ?? const AccountState();
    if (prev.activeAccountUuid != accountUuid) return;

    state = AsyncData(prev.copyWith(activeAddress: address));
    log('AccountNotifier: active address updated for $accountUuid');
  }

  /// Reads the active account's receive address again. It changes on its own
  /// once the account's new keys take over from its old ones.
  Future<void> refreshActiveAddress() async {
    final accountUuid = state.value?.activeAccountUuid;
    if (accountUuid == null) return;
    final sessionGeneration = _storage.sessionGeneration;
    final String address;
    try {
      address = await rust_wallet.getUnifiedAddress(
        dbPath: await _getDbPath(),
        network: await _getNetwork(),
        accountUuid: accountUuid,
      );
    } catch (e) {
      log('refreshActiveAddress: failed to get address: $e');
      return;
    }
    if (!ref.mounted ||
        ref.read(appSecurityProvider).requiresUnlock ||
        !_storage.isSessionGenerationCurrent(sessionGeneration) ||
        state.value?.activeAddress == address) {
      return;
    }
    updateActiveAddressForAccount(accountUuid, address);
  }

  /// Import a hardware wallet account using UFVK from Keystone.
  ///
  /// Keystone accounts may be the first account in the wallet. If no `Derived`
  /// account exists yet, this can create a wallet DB containing only `Imported`
  /// accounts. That future seed-requiring migration risk is a product tradeoff
  /// we accept for Keystone-first onboarding.
  ///
  /// [newKeys] are the account's keys from NU9 on, when its connect code has
  /// them.
  Future<void> importKeystoneAccount({
    required String name,
    required String ufvk,
    required List<int> seedFingerprint,
    required int zip32Index,
    required int birthdayHeight,
    Uint8List? newKeys,
    String profilePictureId = kDefaultProfilePictureId,
  }) => ref
      .read(linuxKeyringCoordinatorProvider)
      .runMutation(
        () => _importKeystoneAccount(
          name: name,
          ufvk: ufvk,
          seedFingerprint: seedFingerprint,
          zip32Index: zip32Index,
          birthdayHeight: birthdayHeight,
          newKeys: newKeys,
          profilePictureId: profilePictureId,
        ),
      );

  Future<void> _importKeystoneAccount({
    required String name,
    required String ufvk,
    required List<int> seedFingerprint,
    required int zip32Index,
    required int birthdayHeight,
    Uint8List? newKeys,
    String profilePictureId = kDefaultProfilePictureId,
  }) async {
    String? firstWalletDbPath;
    String? firstWalletNetwork;
    try {
      final accountName = normalizeAccountName(name);
      validateAccountName(accountName);
      if (!isKnownProfilePictureId(profilePictureId)) {
        throw ArgumentError.value(
          profilePictureId,
          'profilePictureId',
          'Unknown profile picture id',
        );
      }
      final normalizedProfilePictureId = normalizeProfilePictureId(
        profilePictureId,
      );
      final prev = state.value ?? const AccountState();
      final dbPath = await _getDbPath();
      final network = await _getNetwork();
      if (prev.accounts.isEmpty) {
        await _assertFirstWalletDbIsEmpty(dbPath, network);
        await _recordPendingHardwareSetup(
          network: network,
          name: accountName,
          profilePictureId: normalizedProfilePictureId,
          ufvk: ufvk,
          zip32AccountIndex: zip32Index,
          birthdayHeight: birthdayHeight,
          hardwareSignerKind: HardwareSignerKind.keystone,
        );
        firstWalletDbPath = dbPath;
        firstWalletNetwork = network;
      }

      final result = await rust_wallet.importHardwareAccount(
        dbPath: dbPath,
        network: network,
        name: accountName,
        ufvkString: ufvk,
        seedFingerprint: seedFingerprint,
        zip32Index: zip32Index,
        birthdayHeight: BigInt.from(birthdayHeight),
        hardwareSignerKind: HardwareSignerKind.keystone.name,
        keystoneNewKeys: newKeys,
      );
      final accountUuid = result.accountUuid;
      final address = result.unifiedAddress;

      // Save account info (no mnemonic — hardware wallet)
      final newAccount = AccountInfo(
        uuid: accountUuid,
        name: accountName,
        order: prev.accounts.length,
        isHardware: true,
        hardwareSignerKind: HardwareSignerKind.keystone,
        birthdayHeight: birthdayHeight,
        zip32AccountIndex: zip32Index,
        profilePictureId: normalizedProfilePictureId,
      );
      final updated = [...prev.accounts, newAccount];
      await _saveAccounts(updated);
      await _storage.writeString(_activeAccountKey, accountUuid);

      _registerInitialAccounts([
        accountUuid,
      ], AccountInitializationKind.restored);
      state = AsyncData(
        AccountState(
          accounts: updated,
          activeAccountUuid: accountUuid,
          activeAddress: address,
        ),
      );
      if (firstWalletDbPath != null) await _clearPendingAccountSetup();
      log('importKeystoneAccount: uuid=$accountUuid');
    } catch (e, st) {
      if (firstWalletDbPath != null) {
        await _preservePartialFirstWalletSetup(
          firstWalletDbPath,
          firstWalletNetwork!,
          e,
          st,
        );
      }
      log('importKeystoneAccount: ERROR: $e\n$st');
      rethrow;
    }
  }

  /// Import a Ledger-backed account using the UFVK approved on the device.
  Future<void> importLedgerAccount({
    required String name,
    required String ufvk,
    required List<int> seedFingerprint,
    required int zip32Index,
    required int birthdayHeight,
    String profilePictureId = kDefaultProfilePictureId,
    String? hardwareReceiveKey,
    LedgerConnectionTransport? connectionTransport,
    String? ledgerDeviceId,
    String? ledgerDeviceName,
    String? ledgerDeviceModel,
  }) => ref
      .read(linuxKeyringCoordinatorProvider)
      .runMutation(
        () => _importLedgerAccount(
          name: name,
          ufvk: ufvk,
          seedFingerprint: seedFingerprint,
          zip32Index: zip32Index,
          birthdayHeight: birthdayHeight,
          profilePictureId: profilePictureId,
          hardwareReceiveKey: hardwareReceiveKey,
          connectionTransport: connectionTransport,
          ledgerDeviceId: ledgerDeviceId,
          ledgerDeviceName: ledgerDeviceName,
          ledgerDeviceModel: ledgerDeviceModel,
        ),
      );

  Future<void> _importLedgerAccount({
    required String name,
    required String ufvk,
    required List<int> seedFingerprint,
    required int zip32Index,
    required int birthdayHeight,
    String profilePictureId = kDefaultProfilePictureId,
    String? hardwareReceiveKey,
    LedgerConnectionTransport? connectionTransport,
    String? ledgerDeviceId,
    String? ledgerDeviceName,
    String? ledgerDeviceModel,
  }) async {
    String? firstWalletDbPath;
    String? firstWalletNetwork;
    try {
      // A first mobile account requires a prepared passcode session. Existing
      // wallets must be unlocked; route arguments alone never authorize import.
      if (kAppFormFactor == AppFormFactor.mobile) {
        final security = ref.read(appSecurityProvider);
        final firstAccount = state.value?.accounts.isEmpty == true;
        final preparedSetup = ref
            .read(appSecurityProvider.notifier)
            .hasPreparedPasswordSetup;
        if (!(security.isPasswordConfigured && security.isUnlocked) &&
            !(firstAccount && preparedSetup)) {
          throw StateError(
            'Set up and unlock your wallet before adding a Ledger account.',
          );
        }
      }
      final accountName = normalizeAccountName(name);
      validateAccountName(accountName);
      if (!isKnownProfilePictureId(profilePictureId)) {
        throw ArgumentError.value(
          profilePictureId,
          'profilePictureId',
          'Unknown profile picture id',
        );
      }
      final normalizedProfilePictureId = normalizeProfilePictureId(
        profilePictureId,
      );
      final prev = state.value ?? const AccountState();
      final dbPath = await _getDbPath();
      final network = await _getNetwork();
      if (prev.accounts.isEmpty) {
        await _assertFirstWalletDbIsEmpty(dbPath, network);
        await _recordPendingHardwareSetup(
          network: network,
          name: accountName,
          profilePictureId: normalizedProfilePictureId,
          ufvk: ufvk,
          zip32AccountIndex: zip32Index,
          birthdayHeight: birthdayHeight,
          hardwareSignerKind: HardwareSignerKind.ledger,
          ledgerLastTransport: connectionTransport,
          ledgerDeviceId: ledgerDeviceId,
          ledgerDeviceName: ledgerDeviceName,
          ledgerDeviceModel: ledgerDeviceModel,
        );
        firstWalletDbPath = dbPath;
        firstWalletNetwork = network;
      }

      final result = await rust_wallet.importHardwareAccount(
        dbPath: dbPath,
        network: network,
        name: accountName,
        ufvkString: ufvk,
        seedFingerprint: seedFingerprint,
        zip32Index: zip32Index,
        birthdayHeight: BigInt.from(birthdayHeight),
        hardwareSignerKind: HardwareSignerKind.ledger.name,
        hardwareReceiveKey: hardwareReceiveKey,
      );
      final accountUuid = result.accountUuid;
      final address = result.unifiedAddress;

      final newAccount = AccountInfo(
        uuid: accountUuid,
        name: accountName,
        order: prev.accounts.length,
        isHardware: true,
        hardwareSignerKind: HardwareSignerKind.ledger,
        birthdayHeight: birthdayHeight,
        zip32AccountIndex: zip32Index,
        ledgerLastTransport: connectionTransport,
        ledgerDeviceId: ledgerDeviceId,
        ledgerDeviceName: ledgerDeviceName,
        ledgerDeviceModel: ledgerDeviceModel,
        profilePictureId: normalizedProfilePictureId,
      );
      final updated = [...prev.accounts, newAccount];
      await _saveAccounts(updated);
      await _storage.writeString(_activeAccountKey, accountUuid);

      _registerInitialAccounts([
        accountUuid,
      ], AccountInitializationKind.restored);
      state = AsyncData(
        AccountState(
          accounts: updated,
          activeAccountUuid: accountUuid,
          activeAddress: address,
        ),
      );
      if (firstWalletDbPath != null) await _clearPendingAccountSetup();
      log('importLedgerAccount: uuid=$accountUuid');
    } catch (e, st) {
      if (firstWalletDbPath != null) {
        await _preservePartialFirstWalletSetup(
          firstWalletDbPath,
          firstWalletNetwork!,
          e,
          st,
        );
      }
      log('importLedgerAccount: ERROR: $e\n$st');
      rethrow;
    }
  }

  Future<LinkedWalletAccountsImportResult> importLinkedWalletAccounts({
    required String network,
    required List<LinkedWalletAccountImport> accountsToImport,
  }) => ref
      .read(linuxKeyringCoordinatorProvider)
      .runMutation(
        () => _importLinkedWalletAccounts(
          network: network,
          accountsToImport: accountsToImport,
        ),
      );

  Future<LinkedWalletAccountsImportResult> _importLinkedWalletAccounts({
    required String network,
    required List<LinkedWalletAccountImport> accountsToImport,
  }) async {
    if (accountsToImport.any(
      (input) =>
          input.isHardware &&
          input.hardwareSignerKind != null &&
          input.hardwareSignerKind != HardwareSignerKind.keystone &&
          input.hardwareSignerKind != HardwareSignerKind.ledger,
    )) {
      throw StateError('This signer cannot be imported in a wallet link.');
    }
    if (accountsToImport.isEmpty) {
      throw ArgumentError.value(
        accountsToImport,
        'accountsToImport',
        'Select at least one wallet link account.',
      );
    }

    String? firstWalletDbPath;
    String? firstWalletNetwork;
    try {
      final prev = state.value ?? const AccountState();
      final normalizedNetwork = await _validateLinkedWalletNetwork(
        network: network,
        current: prev,
      );

      final dbPath = await _getDbPath();
      if (prev.accounts.isEmpty) {
        await _assertFirstWalletDbIsEmpty(dbPath, normalizedNetwork);
        await _storage.writeString(_networkKey, normalizedNetwork);
        await _recordPendingLinkedSetup(normalizedNetwork, accountsToImport);
        firstWalletDbPath = dbPath;
        firstWalletNetwork = normalizedNetwork;
        await _deleteExistingDb(dbPath);
      }

      final importedAccounts = <AccountInfo>[];
      String? firstImportedUuid;
      String? firstImportedAddress;
      var nextOrder = prev.accounts.length;
      var skippedDuplicateCount = 0;

      for (final input in accountsToImport) {
        late final String accountUuid;
        late final String unifiedAddress;
        late final bool isSeedAnchor;
        try {
          if (input.isHardware) {
            final result = await rust_wallet.importHardwareAccount(
              dbPath: dbPath,
              network: normalizedNetwork,
              name: input.name,
              ufvkString: input.ufvk ?? '',
              seedFingerprint: input.seedFingerprint ?? const [],
              zip32Index: input.zip32AccountIndex,
              birthdayHeight: BigInt.from(input.birthdayHeight),
              hardwareSignerKind:
                  (input.hardwareSignerKind ?? HardwareSignerKind.keystone)
                      .name,
            );
            accountUuid = result.accountUuid;
            unifiedAddress = result.unifiedAddress;
            isSeedAnchor = false;
          } else {
            final result = await rust_wallet.importSoftwareAccountAtIndex(
              mnemonic: input.mnemonic ?? '',
              bip39Passphrase: input.bip39Passphrase,
              birthdayHeight: BigInt.from(input.birthdayHeight),
              network: normalizedNetwork,
              dbPath: dbPath,
              name: input.name,
              zip32AccountIndex: input.zip32AccountIndex,
              isFirstWalletAccount:
                  prev.accounts.isEmpty && importedAccounts.isEmpty,
            );
            accountUuid = result.accountUuid;
            unifiedAddress = result.unifiedAddress;
            isSeedAnchor = result.isSeedAnchor;
          }
        } catch (error) {
          if (isWalletLinkDuplicateImportError(error)) {
            skippedDuplicateCount += 1;
            log(
              'importLinkedWalletAccounts: skipped duplicate '
              '${input.isHardware ? 'hardware' : 'software'} account '
              '"${input.name}"',
            );
            continue;
          }
          rethrow;
        }
        if (!input.isHardware) {
          await _storage.writeAccountMnemonic(
            accountUuid,
            input.mnemonic ?? '',
            bip39Passphrase: input.bip39Passphrase,
          );
        }
        firstImportedUuid ??= accountUuid;
        firstImportedAddress ??= unifiedAddress;
        importedAccounts.add(
          AccountInfo(
            uuid: accountUuid,
            name: input.name,
            order: nextOrder,
            isHardware: input.isHardware,
            hardwareSignerKind: input.isHardware
                ? input.hardwareSignerKind ?? HardwareSignerKind.keystone
                : null,
            isSeedAnchor: isSeedAnchor,
            profilePictureId: normalizeProfilePictureId(
              input.profilePictureId ?? kDefaultProfilePictureId,
            ),
            walletLinkSourceAccountUuid: _normalizedOptionalString(
              input.sourceAccountUuid,
            ),
          ),
        );
        nextOrder += 1;
      }

      final updated = [...prev.accounts, ...importedAccounts];
      final activeAccountUuid = prev.activeAccountUuid ?? firstImportedUuid;
      final activeAddress = prev.activeAccountUuid == null
          ? firstImportedAddress
          : prev.activeAddress;
      await _saveAccounts(updated);
      if (activeAccountUuid == null) {
        await _storage.delete(_activeAccountKey);
      } else {
        await _storage.writeString(_activeAccountKey, activeAccountUuid);
      }

      _registerInitialAccounts(
        importedAccounts.map((a) => a.uuid),
        AccountInitializationKind.restored,
      );
      state = AsyncData(
        AccountState(
          accounts: updated,
          activeAccountUuid: activeAccountUuid,
          activeAddress: activeAddress,
        ),
      );
      if (prev.accounts.isEmpty) await _clearPendingAccountSetup();
      log(
        'importLinkedWalletAccounts: success, '
        'imported=${importedAccounts.length}, '
        'duplicates=$skippedDuplicateCount, active=$activeAccountUuid',
      );
      return LinkedWalletAccountsImportResult(
        importedCount: importedAccounts.length,
        skippedDuplicateCount: skippedDuplicateCount,
      );
    } catch (e, st) {
      if (firstWalletDbPath != null) {
        await _preservePartialFirstWalletSetup(
          firstWalletDbPath,
          firstWalletNetwork!,
          e,
          st,
        );
      }
      log('importLinkedWalletAccounts: ERROR: $e\n$st');
      rethrow;
    }
  }

  Future<void> validateLinkedWalletNetwork(String network) async {
    final current = state.value ?? await future;
    await _validateLinkedWalletNetwork(network: network, current: current);
  }

  Future<Set<String>> alreadyImportedWalletLinkSourceAccountUuids({
    required String network,
    required Iterable<LinkedWalletAccountImport> accountsToCheck,
  }) async {
    final inputs = accountsToCheck.toList(growable: false);
    if (inputs.isEmpty) return const <String>{};

    final prev = await future;
    if (prev.accounts.isEmpty) return const <String>{};

    final normalizedNetwork = normalizeZcashNetworkName(network);
    final storedNetwork = await _getNetwork();
    if (storedNetwork != normalizedNetwork) return const <String>{};

    final importedSourceUuids = <String>{};
    for (final account in prev.accounts) {
      final sourceUuid = _normalizedOptionalString(
        account.walletLinkSourceAccountUuid,
      );
      if (sourceUuid != null) importedSourceUuids.add(sourceUuid);
    }
    final alreadyImported = <String>{};
    final dbPath = await _getDbPath();

    for (final input in inputs) {
      final sourceUuid = _normalizedOptionalString(input.sourceAccountUuid);
      if (sourceUuid == null) continue;
      if (importedSourceUuids.contains(sourceUuid)) {
        alreadyImported.add(sourceUuid);
        continue;
      }
      if (input.isHardware) continue;

      final mnemonic = input.mnemonic?.trim();
      if (mnemonic == null || mnemonic.isEmpty) continue;
      try {
        final isImported = await rust_wallet
            .isSoftwareWalletLinkAccountImported(
              mnemonic: mnemonic,
              bip39Passphrase: input.bip39Passphrase,
              network: normalizedNetwork,
              dbPath: dbPath,
              zip32AccountIndex: input.zip32AccountIndex,
            );
        if (isImported) alreadyImported.add(sourceUuid);
      } catch (error, stackTrace) {
        log(
          'alreadyImportedWalletLinkSourceAccountUuids: '
          'software preflight failed for "${input.name}": $error\n$stackTrace',
        );
      }
    }

    return alreadyImported;
  }

  /// Check if the active account is a hardware wallet account.
  bool get isActiveAccountHardware {
    final active = state.value?.activeAccount;
    return active?.isHardware ?? false;
  }

  /// Check if a specific account is a hardware wallet account.
  bool isHardwareAccount(String uuid) {
    final accounts = state.value?.accounts ?? const <AccountInfo>[];
    for (final account in accounts) {
      if (account.uuid == uuid) return account.isHardware;
    }
    return false;
  }

  HardwareSignerKind? hardwareSignerKindForAccount(String uuid) {
    final accounts = state.value?.accounts ?? const <AccountInfo>[];
    for (final account in accounts) {
      if (account.uuid == uuid) return account.hardwareSignerKind;
    }
    return null;
  }

  bool isKeystoneAccount(String uuid) =>
      hardwareSignerKindForAccount(uuid) == HardwareSignerKind.keystone;

  bool isLedgerAccount(String uuid) =>
      hardwareSignerKindForAccount(uuid) == HardwareSignerKind.ledger;

  /// Get the mnemonic for the active account.
  Future<String?> getActiveMnemonic() async {
    final uuid = state.value?.activeAccountUuid;
    if (uuid == null) return null;
    return _storage.readAccountMnemonic(uuid, requireUnlockedSession: true);
  }

  /// Get the mnemonic for a specific account.
  Future<String?> getMnemonicForAccount(String uuid) async {
    return _storage.readAccountMnemonic(uuid, requireUnlockedSession: true);
  }

  Future<SoftwareWalletSecret?> getSoftwareWalletSecretForAccount(
    String uuid,
  ) async {
    return _storage.readAccountSoftwareWalletSecret(
      uuid,
      requireUnlockedSession: true,
    );
  }

  Future<Uint8List?> getMnemonicBytesForAccount(String uuid) async {
    return _storage.readAccountMnemonicBytes(
      uuid,
      requireUnlockedSession: true,
    );
  }

  // ======================== Helpers ========================

  Future<void> _saveAccounts(List<AccountInfo> accounts) async {
    final json = jsonEncode(accounts.map((a) => a.toJson()).toList());
    await _storage.writeString(_accountsKey, json);
  }

  String? _nextActiveAccountUuid({
    required AccountState previousState,
    required AccountInfo removedAccount,
    required List<AccountInfo> remainingAccounts,
  }) {
    return resolveNextActiveAccountUuidAfterRemoval(
      previousState: previousState,
      removedAccount: removedAccount,
      remainingAccounts: remainingAccounts,
    );
  }

  Future<String?> _nextActiveAddress(
    AccountState prev,
    String? nextActiveUuid,
    String dbPath,
    String network,
  ) async {
    if (nextActiveUuid == null) return null;
    if (nextActiveUuid == prev.activeAccountUuid) return prev.activeAddress;
    try {
      return await rust_wallet.getUnifiedAddress(
        dbPath: dbPath,
        network: network,
        accountUuid: nextActiveUuid,
      );
    } catch (e) {
      log('removeAccount: failed to get next active address: $e');
      return null;
    }
  }

  Future<String> _getDbPath() async {
    return getWalletDbPath();
  }

  Future<BigInt> _fetchCreationBirthdayHeight() async {
    try {
      return await ref
          .read(rpcEndpointFailoverProvider.notifier)
          .getCreationBirthdayHeight();
    } catch (e, st) {
      Error.throwWithStackTrace(
        WalletCreationCurrentBlockHeightException(e),
        st,
      );
    }
  }

  Future<String> _getNetwork() async {
    return resolveStoredOrDefaultZcashNetworkName(
      await _storage.readString(_networkKey),
    );
  }

  Future<String> _validateLinkedWalletNetwork({
    required String network,
    required AccountState current,
  }) async {
    final normalizedNetwork = normalizeZcashNetworkName(network);
    if (current.accounts.isEmpty) {
      final currentNetwork = normalizeZcashNetworkName(
        ref.read(rpcEndpointProvider).networkName,
      );
      if (currentNetwork != normalizedNetwork) {
        throw const WalletLinkNetworkMismatchException(
          'Linked wallet network does not match the current app network.', // l10n-ignore: log text; screens show onboardingWalletLinkNetworkMismatch
        );
      }
    } else {
      final storedNetwork = await _getNetwork();
      if (storedNetwork != normalizedNetwork) {
        throw const WalletLinkNetworkMismatchException(
          'Linked wallet network does not match the current wallet.', // l10n-ignore: log text; screens show onboardingWalletLinkNetworkMismatch
        );
      }
    }
    return normalizedNetwork;
  }

  /// Deletes the wallet database at [dbPath] and everything kept beside it.
  /// Directories go first: when one cannot be deleted the database is still
  /// intact, so the caller keeps its stored name and a retry finds it.
  Future<void> _deleteExistingDb(String dbPath) async {
    // Activity caches keep a read connection between pages. Close it before
    // deleting the database, including on platforms that disallow unlinking
    // an open SQLite file.
    if (File(dbPath).existsSync()) {
      await rust_wallet.evictWalletSummaryCache(dbPath: dbPath);
    }
    for (final path in walletDbCleanupDirectories(dbPath)) {
      final directory = Directory(path);
      if (directory.existsSync()) {
        directory.deleteSync(recursive: true);
      }
    }
    for (final path in walletDbCleanupPaths(dbPath)) {
      final file = File(path);
      if (file.existsSync()) {
        file.deleteSync();
      }
    }
  }

  Future<void> _replaceDbForFirstWallet(String dbPath, String network) async {
    await _assertFirstWalletDbIsEmpty(dbPath, network);
    await _deleteExistingDb(dbPath);
  }

  Future<void> _assertFirstWalletDbIsEmpty(
    String dbPath,
    String network,
  ) async {
    try {
      if (!rust_wallet.walletExists(dbPath: dbPath)) return;
      final accounts = await rust_wallet.listAccounts(
        dbPath: dbPath,
        network: network,
      );
      if (accounts.isEmpty) return;
      throw StateError('The wallet DB already contains an account.');
    } catch (error, stackTrace) {
      Error.throwWithStackTrace(
        WalletAccountStateUncertainException(error),
        stackTrace,
      );
    }
  }
}

@visibleForTesting
bool isWalletLinkDuplicateImportError(Object error) {
  final message = _normalizedExceptionMessage(error);
  return message == _duplicateSoftwareAccountImportMessage ||
      message == _duplicateKeystoneAccountImportMessage ||
      message == _duplicateLedgerAccountImportMessage ||
      (message.contains('account corresponding to the data provided') &&
          message.contains('already exists in the wallet'));
}

String? _normalizedOptionalString(String? value) {
  final normalized = value?.trim();
  return normalized == null || normalized.isEmpty ? null : normalized;
}

String _normalizedExceptionMessage(Object error) {
  const exceptionPrefix = 'Exception: ';
  var message = error.toString();
  if (message.startsWith(exceptionPrefix)) {
    message = message.substring(exceptionPrefix.length);
  }
  final anyhowMatch = RegExp(r'^AnyhowException\((.*)\)$').firstMatch(message);
  if (anyhowMatch != null) {
    message = anyhowMatch.group(1)!;
  }
  return message;
}

final accountProvider = AsyncNotifierProvider<AccountNotifier, AccountState>(
  AccountNotifier.new,
);

/// Removes every isolated payment-link claim database or reports the failure
/// to the reset coordinator. A wallet reset is network-wide, so no `network`
/// filter is passed and every network's claim wallets go.
@visibleForTesting
Future<void> clearPaymentLinkClaimWalletsForReset({
  Future<void> Function() deleteDirectories =
      _deleteAllPaymentLinkClaimWalletDirectories,
}) => deleteDirectories();

Future<void> _deleteAllPaymentLinkClaimWalletDirectories() =>
    deletePaymentLinkClaimWalletDirectories();

@visibleForTesting
String? resolveNextActiveAccountUuidAfterRemoval({
  required AccountState previousState,
  required AccountInfo removedAccount,
  required List<AccountInfo> remainingAccounts,
}) {
  if (remainingAccounts.isEmpty) return null;
  if (previousState.activeAccountUuid != removedAccount.uuid &&
      remainingAccounts.any((a) => a.uuid == previousState.activeAccountUuid)) {
    return previousState.activeAccountUuid;
  }
  final nextIndex = removedAccount.order
      .clamp(0, remainingAccounts.length - 1)
      .toInt();
  return remainingAccounts[nextIndex].uuid;
}

/// Removes the Tor state a wallet reset leaves outside the wallet DB and
/// secure storage: the arti data directory (persisted guard selection and
/// directory cache) and the saved route preference. Neither holds key
/// material, but both are durable evidence of Tor use on this machine.
///
/// [switchRouteToDirect] must leave Rust off the Tor client: arti keeps the
/// files in its data directory open for as long as the client runs, so the
/// directory is left alone when that step fails.
///
/// Best-effort by contract — a reset that already destroyed the wallet must
/// not be reported as failed because this cleanup could not finish.
@visibleForTesting
Future<void> clearTorPrivacyStateForReset({
  required Future<void> Function() switchRouteToDirect,
  Future<String> Function() resolveTorDirectory = getTorDataDirectoryPath,
  Future<SharedPreferences> Function() openPreferences =
      SharedPreferences.getInstance,
}) async {
  try {
    await switchRouteToDirect();
    final directory = Directory(await resolveTorDirectory());
    if (directory.existsSync()) {
      directory.deleteSync(recursive: true);
    }
  } catch (e, st) {
    log('resetWallet: tor data directory cleanup failed: $e\n$st');
  }
  try {
    final preferences = await openPreferences();
    await preferences.remove(kTorEnabledPreferenceKey);
  } catch (e, st) {
    log('resetWallet: tor route preference cleanup failed: $e\n$st');
  }
}

/// Directories kept beside the wallet database at [dbPath], deleted with it:
/// private transparent recovery's companions.
@visibleForTesting
List<String> walletDbCleanupDirectories(String dbPath) => [
  transparentRecoveryCompanionDirectory(dbPath),
];

@visibleForTesting
List<String> walletDbCleanupPaths(String dbPath) {
  // Voting persists to a deterministic SQLite sidecar next to the wallet DB.
  final targets = [dbPath, '$dbPath$_votingSidecarSuffix'];
  return [
    for (final target in targets)
      for (final suffix in _sqliteCompanionSuffixes) '$target$suffix',
    '$dbPath$_receiveCacheSidecarSuffix',
  ];
}
