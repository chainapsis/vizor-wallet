import '../features/send/services/quantum_safe_operation_lifecycle.dart';
import 'dart:async';
import '../core/zcash/quantum_safe_tip_retry.dart';
import '../features/quantum_safe/private_retrieval.dart';
import 'sync_provider.dart';
import 'post_quantum_activation_provider.dart';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../main.dart' show log;
import '../app_bootstrap.dart';
import '../core/config/network_config.dart';
import '../features/ledger/services/ledger_mobile_ble_service.dart';
import '../features/ledger/services/ledger_receive_progress.dart';
import '../features/quantum_safe/quantum_safe_hardware.dart';
import '../core/storage/wallet_paths.dart';
import '../features/quantum_safe/post_quantum_native.dart' as rust_sync;
import '../rust/api/wallet.dart' as rust_wallet;
import '../features/quantum_safe/post_quantum_native.dart' as pq_native;
import 'account_provider.dart';
import 'app_security_provider.dart';
import 'enhance_pir_provider.dart';
import 'rpc_endpoint_provider.dart';
import 'quantum_safe_discovery_provider.dart';

/// Whether the active account can receive Quantum-Safe funds; see
/// [quantumSafeAccountSupported].
final quantumSafeReceiveAvailableProvider = Provider<bool>((ref) {
  final account = ref.watch(
    accountProvider.select((s) => s.value?.activeAccount),
  );
  return ref.watch(postQuantumActiveProvider) &&
      quantumSafeAccountSupported(
        account,
        ref.watch(bonsaiHardwareEnabledProvider),
        networkName: ref.watch(
          rpcEndpointProvider.select((endpoint) => endpoint.networkName),
        ),
      );
});

final receiveAddressServiceProvider = Provider<ReceiveAddressService>((ref) {
  return ReceiveAddressService(ref);
});

class ReceiveAddressBusyException implements Exception {
  const ReceiveAddressBusyException(this.cause);

  final Object cause;

  @override
  String toString() {
    return 'Wallet is busy. Try again in a moment.'; // l10n-ignore: exception text; only logged
  }
}

enum ReceiveAddressRequest {
  shielded('shielded'),
  orchard('orchard');

  const ReceiveAddressRequest(this.wireName);

  final String wireName;
}

class HardwareAddressSyncPending implements Exception {
  const HardwareAddressSyncPending();
}

class HardwareAddressPreparationRequired implements Exception {
  const HardwareAddressPreparationRequired();
}

class ReceiveAddressService {
  ReceiveAddressService(this._ref);

  static const _databaseLockRetryDelays = [
    Duration(milliseconds: 300),
    Duration(seconds: 1),
    Duration(seconds: 2),
  ];

  final Ref _ref;
  final Map<String, String> _transparentAddressCache = {};

  Future<String> loadShieldedAddress({
    required String accountUuid,
    String? currentShieldedAddress,
  }) async {
    if (currentShieldedAddress != null && currentShieldedAddress.isNotEmpty) {
      return currentShieldedAddress;
    }

    final dbPath = await getWalletDbPath();
    final network = _network;

    return _withDatabaseLockRetry(
      operationName: 'load shielded receive address', // l10n-ignore: log label
      operation: () => rust_wallet.getUnifiedAddress(
        dbPath: dbPath,
        network: network,
        accountUuid: accountUuid,
      ),
    );
  }

  String? getCachedTransparentAddress(String accountUuid) {
    return _transparentAddressCache[accountUuid];
  }

  Future<String> loadTransparentReceiveAddress({
    required String accountUuid,
  }) async {
    final dbPath = await getWalletDbPath();
    final network = _network;

    final transparentAddress = await _withDatabaseLockRetry(
      operationName:
          'load transparent receive address', // l10n-ignore: log label
      operation: () => rust_wallet.getTransparentReceiveAddress(
        dbPath: dbPath,
        network: network,
        accountUuid: accountUuid,
      ),
    );

    _transparentAddressCache[accountUuid] = transparentAddress;
    return transparentAddress;
  }

  /// Read the Rust-owned display slot before doing any preparation. Existing
  /// addresses do not depend on spendability or the current foreground scan.
  Future<String?> readCachedBonsaiReceiveAddress(
    String accountUuid,
  ) => _ref.read(quantumSafeOperationLifecycleProvider).run(() async {
    final account = _ref.read(accountProvider).value?.activeAccount;
    final path = await _ref.read(quantumSafeWalletDbPathProvider)();
    final address = await pq_native.getCachedBonsaiReceiveAddress(
      dbPath: path,
      network: _network,
      accountUuid: accountUuid,
    );
    if (address != null ||
        account == null ||
        !account.isHardware ||
        account.uuid != accountUuid) {
      return address;
    }
    final stored = await rust_wallet.hasHardwareReceiveKey(
      dbPath: path,
      accountUuid: accountUuid,
    );
    if (account.isLedger && stored) throw const HardwareAddressSyncPending();
    // Only an empty key store can skip discovery on the first load.
    if (account.isKeystone && !stored) throw const KeystoneBonsaiKeysNeeded();
    if (account.isVaultSigner && !stored) {
      throw const VaultQuantumSafeKeyRequired();
    }
    return null;
  });

  Future<String> loadBonsaiReceiveAddress(String accountUuid) async {
    pq_native.ensurePostQuantumBackendAvailable();
    final cached = await readCachedBonsaiReceiveAddress(accountUuid);
    if (cached != null) return cached;
    if (_ref.read(accountProvider).value?.activeAccount?.isLedger == true) {
      throw const HardwareAddressPreparationRequired();
    }
    return prepareBonsaiReceiveAddress(accountUuid);
  }

  /// Transactional callers still prepare against authoritative discovery.
  Future<String> prepareBonsaiReceiveAddress(
    String accountUuid, {
    HardwareKeyPolicy policy = HardwareKeyPolicy.storedOnly,
  }) {
    pq_native.ensurePostQuantumBackendAvailable();
    // Private queries keep a sync's follow-up running for minutes. Discovery
    // only needs the blocks, which are scanned by then.
    final allowFollowup = _ref.read(enhancePirProvider);
    var nextPolicy = policy;
    return retryAfterQuantumSafeTipRace(
      () async {
        await _ref
            .read(syncProvider.notifier)
            .waitForAuthoritativeSpendable(
              accountUuid: accountUuid,
              requireScanComplete: true,
              allowFollowup: allowFollowup,
            );
        return _ref.read(quantumSafeOperationLifecycleProvider).run(() {
          final current = nextPolicy;
          nextPolicy = HardwareKeyPolicy.storedOnly;
          return _loadBonsaiReceiveAddress(accountUuid, current);
        });
      },
      catchUp: () => _ref
          .read(syncProvider.notifier)
          .catchUpToTip(accountUuid: accountUuid, allowFollowup: allowFollowup),
    );
  }

  /// Discovers with the hardware keys already stored, which asks no device.
  /// Null when only the device can provide what is still missing.
  Future<String?> discoverWithStoredKeys(String accountUuid) => _ref
      .read(quantumSafeOperationLifecycleProvider)
      .run(
        () =>
            _discoverReceiveAddress(accountUuid, HardwareKeyPolicy.storedOnly),
      );

  Future<String?> _discoverReceiveAddress(
    String accountUuid,
    HardwareKeyPolicy policy,
  ) async {
    await _ref
        .read(quantumSafeDiscoveryProvider)
        .refresh(accountUuid, policy: policy);
    return pq_native.getBonsaiReceiveAddress(
      dbPath: await _ref.read(quantumSafeWalletDbPathProvider)(),
      network: _network,
      accountUuid: accountUuid,
    );
  }

  Future<String> _loadBonsaiReceiveAddress(
    String accountUuid,
    HardwareKeyPolicy policy,
  ) async {
    final address = await _discoverReceiveAddress(accountUuid, policy);
    if (address == null &&
        _ref.read(accountProvider).value?.activeAccount?.isKeystone == true) {
      throw const KeystoneBonsaiKeysNeeded();
    }
    if (address == null) throw StateError('Bonsai key refill is incomplete.');
    return address;
  }

  Future<String> renewShieldedAddress({required String accountUuid}) async {
    final accountNotifier = _ref.read(accountProvider.notifier);

    final address = await _nextAvailableAddress(
      accountUuid: accountUuid,
      addressRequest: ReceiveAddressRequest.shielded,
    );

    accountNotifier.updateActiveAddressForAccount(accountUuid, address);
    return address;
  }

  Future<String> reserveOrchardAddress({required String accountUuid}) {
    return _nextAvailableAddress(
      accountUuid: accountUuid,
      addressRequest: ReceiveAddressRequest.orchard,
    );
  }

  Future<String> _nextAvailableAddress({
    required String accountUuid,
    required ReceiveAddressRequest addressRequest,
  }) async {
    final dbPath = await getWalletDbPath();
    final network = _network;

    return _withDatabaseLockRetry(
      operationName:
          'reserve shielded receive address', // l10n-ignore: log label
      operation: () => rust_sync.getNextAvailableAddress(
        dbPath: dbPath,
        network: network,
        accountUuid: accountUuid,
        addressRequest: addressRequest.wireName,
      ),
    );
  }

  String get _network {
    final network = _ref.read(appBootstrapProvider).network;
    return network.isEmpty ? kZcashDefaultNetworkName : network;
  }

  Future<T> _withDatabaseLockRetry<T>({
    required String operationName,
    required Future<T> Function() operation,
  }) async {
    for (var attempt = 0; ; attempt++) {
      try {
        return await operation();
      } catch (e) {
        if (!_isDatabaseLockedError(e)) rethrow;

        if (attempt >= _databaseLockRetryDelays.length) {
          log(
            'ReceiveAddressService: $operationName failed after '
            '${attempt + 1} attempts: $e',
          );
          throw ReceiveAddressBusyException(e);
        }

        final delay = _databaseLockRetryDelays[attempt];
        log(
          'ReceiveAddressService: $operationName hit locked DB; retrying in '
          '${delay.inMilliseconds}ms (attempt ${attempt + 1}/'
          '${_databaseLockRetryDelays.length + 1})',
        );
        await Future<void>.delayed(delay);
      }
    }
  }

  bool _isDatabaseLockedError(Object error) {
    final message = error.toString().toLowerCase();
    return message.contains('database is locked') ||
        message.contains('database table is locked') ||
        message.contains('database is busy') ||
        message.contains('database busy') ||
        message.contains('databasebusy') ||
        message.contains('databaselocked') ||
        message.contains('sqlite_busy') ||
        message.contains('sqlite_locked');
  }
}

/// Address display is independent of the spendable-balance state. The native
/// slot is reconciled by PQ discovery; these notifications only read that slot.
/// Retry transient preparation failures on sync. Keystone and Vault key
/// imports explicitly invalidate this lookup after a successful exchange.
final bonsaiReceiveAddressProvider = NotifierProvider.autoDispose
    .family<BonsaiReceiveAddressNotifier, AsyncValue<String>, String>(
      BonsaiReceiveAddressNotifier.new,
    );

class BonsaiReceiveAddressNotifier extends Notifier<AsyncValue<String>> {
  BonsaiReceiveAddressNotifier(this.accountUuid);

  /// Between private discoveries that did not finish.
  static const privateRetryDelay = Duration(seconds: 5);

  /// How often to ask again before Receive offers another server: about three
  /// minutes for one that is catching up, less for one that fails.
  static const maxPendingRetries = 36;
  static const maxServerRetries = 2;

  final String accountUuid;
  int _pendingRetries = 0;
  int _serverRetries = 0;
  Timer? _privateRetry;

  /// Private discovery with a Ledger's stored keys ended without an address.
  /// Later cached misses don't put the screen back to syncing.
  bool _storedKeysSettled = false;
  int _generation = 0;
  bool _reading = false;
  bool _pendingRead = false;
  bool _retryPreparation = false;
  Object? _preparationPrompt;

  /// Preserve the action that started the request while the address is loading.
  Object? get preparationPrompt => _preparationPrompt;

  @override
  AsyncValue<String> build() {
    final account = ref.watch(
      accountProvider.select(
        (s) => (s.value?.activeAccountUuid, s.value?.activeAccount?.isLedger),
      ),
    );
    final locked = ref.watch(
      appSecurityProvider.select((s) => s.requiresUnlock),
    );
    // Rebuild to discard pending reads when the active network changes.
    ref.watch(rpcEndpointProvider.select((s) => s.networkName));
    final generation = ++_generation;
    _reading = false;
    _pendingRead = false;
    _retryPreparation = false;
    _storedKeysSettled = false;
    _preparationPrompt = null;
    _pendingRetries = _serverRetries = 0;
    ref.onDispose(() {
      _generation++;
      _privateRetry?.cancel();
    });
    if (locked ||
        account.$1 != accountUuid ||
        !ref.watch(quantumSafeReceiveAvailableProvider)) {
      return const AsyncLoading();
    }
    try {
      pq_native.ensurePostQuantumBackendAvailable();
    } catch (error, stack) {
      return AsyncError(error, stack);
    }
    void onSync() {
      final prepare =
          state.hasError &&
          state.error is! KeystoneBonsaiKeysNeeded &&
          state.error is! VaultQuantumSafeKeyRequired &&
          account.$2 != true;
      unawaited(_reload(generation, prepare: prepare));
    }

    ref.listen(syncProvider.select((s) => s.value?.isSyncComplete), (
      _,
      complete,
    ) {
      if (complete == true) onSync();
    });
    ref.listen(syncFollowupProvider, (_, _) => onSync());
    ref.listen(quantumSafeDiscoveryRevisionProvider, (_, _) {
      unawaited(_reload(generation, prepare: false));
    });
    // A service can fail before returning a Future. Publish the initial state
    // before any reload path can inspect it, including its error handler.
    unawaited(Future<void>.microtask(() => _reload(generation, prepare: true)));
    return const AsyncLoading();
  }

  /// Only an explicit tap can ask the device again. A failed cache read
  /// must stay a cache read even if the account has no address yet.
  Future<void> retryAddress() async {
    final error = state.error;
    if (_reading || error == null || error is HardwareAddressSyncPending) {
      return;
    }
    if (error is! HardwareAddressPreparationRequired && !_retryPreparation) {
      ref.invalidateSelf();
      return;
    }
    _preparationPrompt = error;
    _storedKeysSettled = false;
    _pendingRetries = _serverRetries = 0;
    state = const AsyncLoading();
    Future<void> prepare() =>
        _reload(_generation, prepare: true, userInitiated: true);
    if (ref.read(accountProvider).value?.activeAccount?.isLedger == true) {
      await ref
          .read(ledgerReceiveProgressProvider.notifier)
          .run(accountUuid, prepare);
    } else {
      await prepare();
    }
  }

  Future<void> _reload(
    int generation, {
    required bool prepare,
    bool userInitiated = false,
    bool storedKeys = false,
  }) async {
    if (!ref.mounted || generation != _generation) return;
    if (_reading) {
      _pendingRead = true;
      return;
    }
    _reading = true;
    try {
      final service = ref.read(receiveAddressServiceProvider);
      final address = userInitiated
          ? await service.prepareBonsaiReceiveAddress(
              accountUuid,
              policy: HardwareKeyPolicy.userInitiated,
            )
          : storedKeys
          ? await service.discoverWithStoredKeys(accountUuid)
          : prepare
          ? await service.loadBonsaiReceiveAddress(accountUuid)
          : await service.readCachedBonsaiReceiveAddress(accountUuid);
      if (!ref.mounted || generation != _generation) return;
      // A successful miss means Rust no longer recognizes the SDK key. This
      // differs from a transient read failure, which preserves the last success.
      // After a failure the slot was never filled, so the error stays.
      if (address != null) {
        _privateRetry?.cancel();
        _pendingRetries = _serverRetries = 0;
        state = AsyncData(address);
      } else if (storedKeys) {
        _storedKeysSettled = true;
        state = AsyncError(
          const HardwareAddressPreparationRequired(),
          StackTrace.current,
        );
      } else if (!state.hasError) {
        state = ref.read(accountProvider).value?.activeAccount?.isLedger == true
            ? AsyncError(
                const HardwareAddressPreparationRequired(),
                StackTrace.current,
              )
            : const AsyncLoading();
      }
    } catch (e, stack) {
      if (_retriesPrivately(e, generation)) return;
      if (!ref.mounted || generation != _generation) return;
      if (privateDiscoveryFailure(e) != null) {
        _storedKeysSettled = true;
      } else if (storedKeys) {
        // Such as a scan still running. The next completed sync asks again.
        return;
      }
      if (e is HardwareAddressSyncPending &&
          _storedKeysSettled &&
          ref.read(enhancePirProvider)) {
        return;
      }
      if (!state.hasValue ||
          e is HardwareAddressSyncPending ||
          e is KeystoneBonsaiKeysNeeded ||
          e is VaultQuantumSafeKeyRequired) {
        if (userInitiated &&
            e is LedgerMobileException &&
            e.failure == LedgerMobileFailure.cancelled) {
          _retryPreparation = false;
          state = AsyncError(const HardwareAddressPreparationRequired(), stack);
        } else {
          _retryPreparation = userInitiated;
          state = AsyncError(e, stack);
        }
      }
    } finally {
      if (generation == _generation) {
        _preparationPrompt = null;
        _reading = false;
        if (_pendingRead) {
          _pendingRead = false;
          unawaited(_reload(generation, prepare: false));
        }
      }
    }
  }

  bool get _isLedger =>
      ref.read(accountProvider).value?.activeAccount?.isLedger == true;

  /// Keeps the address loading while asking a private query server again may
  /// help. The wait is here rather than in Rust, so that nothing holds up
  /// account deletion.
  ///
  /// A Ledger with a stored key shows as syncing meanwhile. Nothing else tells
  /// Receive how private discovery went, so it asks here too, without the
  /// device.
  bool _retriesPrivately(Object error, int generation) {
    if (!ref.mounted || generation != _generation) return false;
    final ledger = _isLedger;
    if (!state.isLoading &&
        !(ledger && state.error is HardwareAddressSyncPending)) {
      return false;
    }
    final ask =
        ledger &&
        error is HardwareAddressSyncPending &&
        ref.read(enhancePirProvider);
    if (!ask) {
      final failure = privateDiscoveryFailure(error);
      if (failure == null || failure == PrivateDiscoveryFailure.incompatible) {
        return false;
      }
      if (failure == PrivateDiscoveryFailure.pending
          ? _pendingRetries++ >= maxPendingRetries
          : _serverRetries++ >= maxServerRetries) {
        return false;
      }
    }
    if (ledger) {
      state = AsyncError(
        const HardwareAddressSyncPending(),
        StackTrace.current,
      );
    }
    if (!ask) {
      _schedulePrivateRetry(generation, privateRetryDelay);
    } else if (_privateRetry?.isActive != true) {
      _schedulePrivateRetry(generation, Duration.zero);
    }
    return true;
  }

  void _schedulePrivateRetry(int generation, Duration delay) {
    _privateRetry?.cancel();
    _privateRetry = Timer(delay, () {
      // A cached read in flight would swallow the retry.
      if (_reading) {
        _schedulePrivateRetry(generation, privateRetryDelay);
        return;
      }
      final ledger = _isLedger;
      unawaited(_reload(generation, prepare: !ledger, storedKeys: ledger));
    });
  }
}
