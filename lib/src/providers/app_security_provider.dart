import 'package:flutter/foundation.dart' show debugPrint, visibleForTesting;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../app_bootstrap.dart';
import '../core/security/password_policy.dart';
import '../core/storage/app_secure_store.dart';
import '../core/storage/ios_keychain_wallet_recovery.dart';
import '../core/storage/linux_keyring_coordinator.dart';
import '../core/storage/wallet_paths.dart';
import '../features/migration/models/ironwood_migration_phases.dart';
import '../rust/api/sync.dart' as rust_sync;
import '../rust/api/wallet.dart' as rust_wallet;
import 'rpc_endpoint_provider.dart';
import 'hide_balance_on_unlock_provider.dart';

const kIronwoodMigrationPasswordChangeBlockedMessage =
    'Cannot change wallet password while Ironwood migration is in progress.'; // l10n-ignore: exception text, never shown

class IronwoodMigrationPasswordChangeBlockedException implements Exception {
  const IronwoodMigrationPasswordChangeBlockedException([this.message]);

  final String? message;

  @override
  String toString() =>
      message ?? kIronwoodMigrationPasswordChangeBlockedMessage;
}

typedef PasswordChangePreflight = Future<void> Function();
typedef PasswordChangeWalletDbPathGetter = Future<String> Function();
typedef PasswordChangeAccountLister =
    Future<List<rust_wallet.AccountInfo>> Function({
      required String dbPath,
      required String network,
    });
typedef PasswordChangeMigrationStatusGetter =
    Future<rust_sync.MigrationStatus> Function({
      required String dbPath,
      required String network,
      required String accountUuid,
    });

final passwordChangeWalletDbPathProvider =
    Provider<PasswordChangeWalletDbPathGetter>((_) => getWalletDbPath);

final passwordChangeAccountListerProvider =
    Provider<PasswordChangeAccountLister>((_) => rust_wallet.listAccounts);

final passwordChangeMigrationStatusProvider =
    Provider<PasswordChangeMigrationStatusGetter>(
      (_) => rust_sync.getOrchardMigrationStatus,
    );

final passwordChangePreflightProvider = Provider<PasswordChangePreflight>((
  ref,
) {
  return () async {
    final network = ref.read(rpcEndpointProvider).networkName;
    final dbPath = await ref.read(passwordChangeWalletDbPathProvider)();
    final accounts = await ref.read(passwordChangeAccountListerProvider)(
      dbPath: dbPath,
      network: network,
    );
    if (accounts.isEmpty) return;

    final getStatus = ref.read(passwordChangeMigrationStatusProvider);
    for (final account in accounts) {
      final status = await getStatus(
        dbPath: dbPath,
        network: network,
        accountUuid: account.uuid,
      );
      if (status.activeRunId != null ||
          isIronwoodMigrationInProgressPhase(status.phase)) {
        throw const IronwoodMigrationPasswordChangeBlockedException();
      }
    }
  };
});

class AppSecurityState {
  const AppSecurityState({
    required this.isPasswordConfigured,
    required this.isUnlocked,
    this.iosKeychainRecoveryPending = false,
    this.iosRecoveryBiometricsPending = false,
  });

  final bool isPasswordConfigured;
  final bool isUnlocked;
  final bool iosKeychainRecoveryPending;
  final bool iosRecoveryBiometricsPending;

  bool get requiresUnlock => isPasswordConfigured && !isUnlocked;

  AppSecurityState copyWith({
    bool? isPasswordConfigured,
    bool? isUnlocked,
    bool? iosRecoveryBiometricsPending,
  }) {
    return AppSecurityState(
      isPasswordConfigured: isPasswordConfigured ?? this.isPasswordConfigured,
      isUnlocked: isUnlocked ?? this.isUnlocked,
      iosKeychainRecoveryPending: iosKeychainRecoveryPending,
      iosRecoveryBiometricsPending:
          iosRecoveryBiometricsPending ?? this.iosRecoveryBiometricsPending,
    );
  }
}

class AppSecurityNotifier extends Notifier<AppSecurityState> {
  AppSecurityNotifier() : _store = AppSecureStore.instance;

  @visibleForTesting
  AppSecurityNotifier.testing({required AppSecureStore store}) : _store = store;

  final AppSecureStore _store;
  bool _isPasswordSetupPrepared = false;
  int? _passwordSetupSessionGeneration;
  int? _passwordSetupRequestGeneration;
  int? _passwordSetupLifecycleGeneration;
  int _lifecycleGeneration = 0;
  int _unlockRequestGeneration = 0;
  int _confirmRequestGeneration = 0;
  int? _pendingUnlockSessionGeneration;
  int? _pendingPasswordMutationGeneration;

  /// True only while this notifier owns an active, prepared setup session.
  /// Provider state remains unconfigured until the account import commits.
  bool get hasPreparedPasswordSetup =>
      _isPasswordSetupPrepared &&
      _passwordSetupRequestGeneration == _unlockRequestGeneration &&
      _passwordSetupLifecycleGeneration == _lifecycleGeneration &&
      _passwordSetupSessionGeneration != null &&
      _store.isAuthenticationGenerationCurrent(
        _passwordSetupSessionGeneration!,
      ) &&
      _store.hasSessionPassword;

  @override
  AppSecurityState build() {
    _lifecycleGeneration++;
    ref.onDispose(() {
      _lifecycleGeneration++;
      final generation = _store.authenticationGeneration;
      if (_pendingUnlockSessionGeneration == generation ||
          _pendingPasswordMutationGeneration == generation) {
        _store.clearSessionPassword();
      }
    });
    final bootstrap = ref.watch(appBootstrapProvider);
    return AppSecurityState(
      isPasswordConfigured: bootstrap.isPasswordConfigured,
      isUnlocked: bootstrap.isUnlocked,
      iosKeychainRecoveryPending: bootstrap.iosKeychainRecoveryPending,
      iosRecoveryBiometricsPending: bootstrap.iosRecoveryBiometricsPending,
    );
  }

  Future<void> configurePassword(String password) => ref
      .read(linuxKeyringCoordinatorProvider)
      .runMutation(() => _configurePassword(password));

  Future<void> _configurePassword(String password) async {
    await preparePasswordSetup(password);
    commitPasswordSetup();
  }

  Future<void> preparePasswordSetup(String password) => ref
      .read(linuxKeyringCoordinatorProvider)
      .runMutation(() => _preparePasswordSetup(password));

  Future<void> _preparePasswordSetup(String password) async {
    final lifecycleGeneration = _lifecycleGeneration;
    final requestGeneration = _unlockRequestGeneration;
    final sessionGeneration = _store.authenticationGeneration;
    _pendingPasswordMutationGeneration = sessionGeneration;
    try {
      if (state.isPasswordConfigured || state.iosKeychainRecoveryPending) {
        throw StateError('Password is already configured.');
      }
      if (_isPasswordSetupPrepared) {
        throw StateError('Password setup is already pending.');
      }
      final issue = requiredWalletPasswordPolicyIssue(password);
      if (issue != null) {
        throw PasswordPolicyViolation(issue);
      }
      // Bootstrap must also recover interrupted ordinary creation/import before
      // an account exists. This marker precedes every first-wallet credential.
      await _store.writePlain(kGiftWalletSetupStartedStorageKey, 'true');
      _checkAuthenticationRequest(
        lifecycleGeneration: lifecycleGeneration,
        sessionGeneration: sessionGeneration,
        isCurrentRequest: requestGeneration == _unlockRequestGeneration,
      );
      // Persist the verifier and open the secure-storage session before account
      // creation/import writes the encrypted mnemonic. Publishing provider state
      // is still delayed until commit so the router never sees half-completed
      // onboarding.
      await _store.configurePassword(password);
      _isPasswordSetupPrepared = true;
      _passwordSetupSessionGeneration = _store.authenticationGeneration;
      _passwordSetupRequestGeneration = requestGeneration;
      _passwordSetupLifecycleGeneration = lifecycleGeneration;
      if (lifecycleGeneration != _lifecycleGeneration ||
          requestGeneration != _unlockRequestGeneration ||
          !_store.isAuthenticationGenerationCurrent(sessionGeneration + 1) ||
          !_store.hasSessionPassword) {
        // Account creation has not started. Discard the stale attempt without
        // reopening its session; the normal setup flow can be retried.
        _isPasswordSetupPrepared = false;
        _passwordSetupSessionGeneration = null;
        if (_store.isAuthenticationGenerationCurrent(sessionGeneration + 1)) {
          _store.clearSessionPassword();
        }
        throw const SecureStorageSessionChangedException();
      }
    } finally {
      _pendingPasswordMutationGeneration = null;
    }
  }

  void commitPasswordSetup() {
    if (!_isPasswordSetupPrepared) {
      throw StateError('Password setup was not prepared.');
    }
    final sessionGeneration = _passwordSetupSessionGeneration;
    _isPasswordSetupPrepared = false;
    _passwordSetupSessionGeneration = null;
    state = AppSecurityState(
      isPasswordConfigured: true,
      isUnlocked:
          sessionGeneration != null &&
          _store.isAuthenticationGenerationCurrent(sessionGeneration) &&
          _store.hasSessionPassword,
    );
  }

  /// Finish a successfully persisted account, including hardware/Wallet Link
  /// imports that have no pending software mnemonic journal to clear.
  Future<void>
  completePasswordSetup() => ref.read(linuxKeyringCoordinatorProvider).runMutation(
    () async {
      commitPasswordSetup();
      try {
        if (await _store.readPlain(kPendingAccountMnemonicStorageKey) == null) {
          await _store.delete(kGiftWalletSetupStartedStorageKey);
        }
      } catch (error) {
        // The account and credential are durable; bootstrap retries marker cleanup.
        debugPrint(
          'Completed password setup marker cleanup failed: ${error.runtimeType}',
        );
      }
    },
  );

  Future<void> rollbackPasswordSetup() => ref
      .read(linuxKeyringCoordinatorProvider)
      .runMutation(() => _rollbackPasswordSetup());

  Future<void> finishPasswordSetupAfterFailure({
    required bool accountMayExist,
  }) async {
    if (accountMayExist) {
      commitPasswordSetup();
    } else {
      await rollbackPasswordSetup();
    }
  }

  Future<void> _rollbackPasswordSetup() async {
    if (!_isPasswordSetupPrepared) return;
    await _store.clearPasswordConfiguration();
    _isPasswordSetupPrepared = false;
    _passwordSetupSessionGeneration = null;
  }

  Future<bool> unlock(String password) async {
    final lifecycleGeneration = _lifecycleGeneration;
    final requestGeneration = ++_unlockRequestGeneration;
    final verification = _store.verifyPassword(password);
    final sessionGeneration = _store.authenticationGeneration;
    _pendingUnlockSessionGeneration = sessionGeneration;
    try {
      final isValid = await verification;
      _checkAuthenticationRequest(
        lifecycleGeneration: lifecycleGeneration,
        sessionGeneration: sessionGeneration,
        isCurrentRequest: requestGeneration == _unlockRequestGeneration,
      );
      if (isValid) {
        await applyHideBalanceOnUnlock(ref);
        _checkAuthenticationRequest(
          lifecycleGeneration: lifecycleGeneration,
          sessionGeneration: sessionGeneration,
          isCurrentRequest: requestGeneration == _unlockRequestGeneration,
        );
        state = state.copyWith(isUnlocked: true);
      }
      return isValid;
    } finally {
      if (requestGeneration == _unlockRequestGeneration) {
        _pendingUnlockSessionGeneration = null;
      }
    }
  }

  bool finishIosKeychainRecovery(int? sessionGeneration) {
    final unlocked =
        sessionGeneration != null &&
        _store.isAuthenticationGenerationCurrent(sessionGeneration) &&
        _store.hasSessionPassword;
    state = AppSecurityState(
      isPasswordConfigured: true,
      isUnlocked: unlocked,
      iosRecoveryBiometricsPending: true,
    );
    return unlocked;
  }

  Future<void> finishIosRecoveryBiometrics() async {
    if (!state.iosRecoveryBiometricsPending) return;
    await _store.delete(kIosRecoveryBiometricsDbNameKey);
    state = state.copyWith(iosRecoveryBiometricsPending: false);
  }

  Future<bool> confirmPassword(String password) async {
    final lifecycleGeneration = _lifecycleGeneration;
    final requestGeneration = ++_confirmRequestGeneration;
    final sessionGeneration = _store.authenticationGeneration;
    if (!isWalletPasswordValid(password)) {
      return false;
    }
    final isValid = await _store.verifyPasswordOnly(password);
    _checkAuthenticationRequest(
      lifecycleGeneration: lifecycleGeneration,
      sessionGeneration: sessionGeneration,
      isCurrentRequest: requestGeneration == _confirmRequestGeneration,
    );
    return isValid;
  }

  void _checkAuthenticationRequest({
    required int lifecycleGeneration,
    required int sessionGeneration,
    required bool isCurrentRequest,
  }) {
    if (lifecycleGeneration != _lifecycleGeneration ||
        !_store.isAuthenticationGenerationCurrent(sessionGeneration) ||
        !isCurrentRequest) {
      throw const SecureStorageSessionChangedException();
    }
  }

  String requireSessionPasswordForNativeSecretUse() {
    return _store.requireSessionPasswordForNativeSecretUse();
  }

  /// Changes the wallet password without using the setup path. The store must
  /// rotate encrypted secure-storage payloads before the verifier is updated.
  Future<bool> changePassword({
    required String currentPassword,
    required String newPassword,
  }) => ref
      .read(linuxKeyringCoordinatorProvider)
      .runMutation(
        () => _changePassword(
          currentPassword: currentPassword,
          newPassword: newPassword,
        ),
      );

  Future<bool> _changePassword({
    required String currentPassword,
    required String newPassword,
  }) async {
    final lifecycleGeneration = _lifecycleGeneration;
    final unlockRequestGeneration = _unlockRequestGeneration;
    final sessionGeneration = _store.authenticationGeneration;
    _pendingPasswordMutationGeneration = sessionGeneration;
    try {
      if (!state.isUnlocked) {
        throw StateError('Wallet must be unlocked to change the password.');
      }
      if (currentPassword == newPassword) {
        throw PasswordPolicyViolation(PasswordPolicyIssue.mustDiffer);
      }
      final newPasswordIssue = requiredWalletPasswordPolicyIssue(newPassword);
      if (newPasswordIssue != null) {
        throw PasswordPolicyViolation(newPasswordIssue);
      }
      await ref.read(passwordChangePreflightProvider)();
      _checkAuthenticationRequest(
        lifecycleGeneration: lifecycleGeneration,
        sessionGeneration: sessionGeneration,
        isCurrentRequest: unlockRequestGeneration == _unlockRequestGeneration,
      );
      final didChange = await _store.changePassword(
        currentPassword: currentPassword,
        newPassword: newPassword,
      );
      // A committed rotation still succeeds after locking, but must not reopen
      // the session. The store only installs the new password for its own session.
      if (didChange &&
          lifecycleGeneration == _lifecycleGeneration &&
          unlockRequestGeneration == _unlockRequestGeneration &&
          _store.isAuthenticationGenerationCurrent(sessionGeneration + 1) &&
          _store.hasSessionPassword) {
        state = state.copyWith(isPasswordConfigured: true, isUnlocked: true);
      }
      return didChange;
    } finally {
      _pendingPasswordMutationGeneration = null;
    }
  }

  void lock() {
    _unlockRequestGeneration++;
    _confirmRequestGeneration++;
    _store.clearSessionPassword();
    state = state.copyWith(isUnlocked: false);
  }

  void reset() {
    _unlockRequestGeneration++;
    _confirmRequestGeneration++;
    _isPasswordSetupPrepared = false;
    _passwordSetupSessionGeneration = null;
    _store.clearSessionPassword();
    state = const AppSecurityState(
      isPasswordConfigured: false,
      isUnlocked: false,
    );
  }
}

final appSecurityProvider =
    NotifierProvider<AppSecurityNotifier, AppSecurityState>(
      AppSecurityNotifier.new,
    );
