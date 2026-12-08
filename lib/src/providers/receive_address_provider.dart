import '../features/send/services/quantum_safe_operation_lifecycle.dart';
import 'dart:async';
import '../core/zcash/quantum_safe_tip_retry.dart';
import 'sync_provider.dart';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../main.dart' show log;
import '../app_bootstrap.dart';
import '../core/config/network_config.dart';
import '../core/config/bonsai_regtest.dart';
import '../core/storage/wallet_paths.dart';
import '../rust/api/sync.dart' as rust_sync;
import '../rust/api/wallet.dart' as rust_wallet;
import 'account_provider.dart';
import 'app_security_provider.dart';
import 'rpc_endpoint_provider.dart';
import 'quantum_safe_discovery_provider.dart';

final quantumSafeReceiveAvailableProvider = Provider<bool>(
  (ref) =>
      ref.watch(bonsaiRegtestConfiguredProvider) &&
      ref.watch(
            accountProvider.select((s) => s.value?.activeAccount?.isHardware),
          ) ==
          false,
);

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
  ///
  /// Throws [BonsaiReuseConsentRequired] when the account's one Quantum-Safe
  /// receiver has been paid and [allowReuse] is false.
  Future<String?> readCachedBonsaiReceiveAddress(
    String accountUuid, {
    bool allowReuse = false,
  }) => _ref.read(quantumSafeOperationLifecycleProvider).run(() async {
    final result = await rust_wallet.getCachedBonsaiReceiveAddress(
      dbPath: await _ref.read(quantumSafeWalletDbPathProvider)(),
      network: _network,
      accountUuid: accountUuid,
      allowReuse: allowReuse,
    );
    if (result == null) return null;
    return _bonsaiAddressOrThrow(result);
  });

  Future<String> loadBonsaiReceiveAddress(
    String accountUuid, {
    bool allowReuse = false,
  }) async {
    final cached = await readCachedBonsaiReceiveAddress(
      accountUuid,
      allowReuse: allowReuse,
    );
    return cached ??
        await prepareBonsaiReceiveAddress(accountUuid, allowReuse: allowReuse);
  }

  /// Transactional callers still prepare against authoritative discovery.
  Future<String> prepareBonsaiReceiveAddress(
    String accountUuid, {
    bool allowReuse = false,
  }) => retryAfterQuantumSafeTipRace(
    () async {
      await _ref
          .read(syncProvider.notifier)
          .waitForAuthoritativeSpendable(
            accountUuid: accountUuid,
            requireScanComplete: true,
          );
      return _ref
          .read(quantumSafeOperationLifecycleProvider)
          .run(
            () =>
                _loadBonsaiReceiveAddress(accountUuid, allowReuse: allowReuse),
          );
    },
    catchUp: () =>
        _ref.read(syncProvider.notifier).catchUpToTip(accountUuid: accountUuid),
  );

  Future<String> _loadBonsaiReceiveAddress(
    String accountUuid, {
    required bool allowReuse,
  }) async {
    // Discovery provisions key 0 from the unlocked seed when the account
    // needs it. If issuance still asks for the key, provision and retry once.
    for (var attempt = 0; attempt < 2; attempt++) {
      await _ref.read(quantumSafeDiscoveryProvider).refresh(accountUuid);
      final result = await rust_wallet.getBonsaiReceiveAddress(
        dbPath: await _ref.read(quantumSafeWalletDbPathProvider)(),
        network: _network,
        accountUuid: accountUuid,
        allowReuse: allowReuse,
      );
      final address = _bonsaiAddressOrThrow(result);
      if (address != null) return address;
    }
    throw StateError('Bonsai key refill is incomplete.');
  }

  String? _bonsaiAddressOrThrow(rust_wallet.BonsaiReceiveAddress result) {
    if (result.reuseConsentRequired) throw const BonsaiReuseConsentRequired();
    return result.address;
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

/// The account's one Quantum-Safe receiver has been paid. Under ZIP 333 every
/// payment to it is publicly linked to the earlier ones, so the wallet shows it
/// again only after the user agrees.
class BonsaiReuseConsentRequired implements Exception {
  const BonsaiReuseConsentRequired();

  @override
  String toString() => 'BonsaiReuseConsentRequired'; // l10n-ignore: diagnostic only
}

/// Address display is independent of the spendable-balance state. The native
/// slot is reconciled by PQ discovery; these notifications only read that slot.
final bonsaiReceiveAddressProvider = NotifierProvider.autoDispose
    .family<BonsaiReceiveAddressNotifier, AsyncValue<String>, String>(
      BonsaiReceiveAddressNotifier.new,
    );

class BonsaiReceiveAddressNotifier extends Notifier<AsyncValue<String>> {
  BonsaiReceiveAddressNotifier(this.accountUuid);
  final String accountUuid;
  int _generation = 0;

  /// Whether the user agreed to show the paid receiver again. Held for this
  /// screen visit only, so every later visit asks again.
  bool _reuseAllowed = false;
  bool _reading = false;
  bool _pendingRead = false;

  @override
  AsyncValue<String> build() {
    final account = ref.watch(
      accountProvider.select(
        (s) => (s.value?.activeAccountUuid, s.value?.activeAccount?.isHardware),
      ),
    );
    final locked = ref.watch(
      appSecurityProvider.select((s) => s.requiresUnlock),
    );
    final network = ref.watch(rpcEndpointProvider.select((s) => s.networkName));
    final generation = ++_generation;
    _reading = false;
    _pendingRead = false;
    ref.onDispose(() => _generation++);
    _reuseAllowed = false;
    if (locked ||
        network != 'regtest' ||
        account.$1 != accountUuid ||
        account.$2 != false) {
      return const AsyncLoading();
    }
    ref.listen(syncProvider.select((s) => s.value?.isSyncComplete), (
      _,
      complete,
    ) {
      if (complete == true) unawaited(_reload(generation, prepare: false));
    });
    ref.listen(syncFollowupProvider, (_, _) {
      unawaited(_reload(generation, prepare: false));
    });
    ref.listen(quantumSafeDiscoveryRevisionProvider, (_, _) {
      unawaited(_reload(generation, prepare: false));
    });
    unawaited(_reload(generation, prepare: true));
    return const AsyncLoading();
  }

  /// The user agreed that payments to the reused receiver are publicly
  /// linked to the earlier ones. Show it.
  void allowReuse() {
    if (_reuseAllowed) return;
    _reuseAllowed = true;
    state = const AsyncLoading();
    unawaited(_reload(_generation, prepare: true));
  }

  Future<void> _reload(int generation, {required bool prepare}) async {
    if (!ref.mounted || generation != _generation) return;
    if (_reading) {
      _pendingRead = true;
      return;
    }
    _reading = true;
    try {
      final service = ref.read(receiveAddressServiceProvider);
      final allowReuse = _reuseAllowed;
      final address = prepare
          ? await service.loadBonsaiReceiveAddress(
              accountUuid,
              allowReuse: allowReuse,
            )
          : await service.readCachedBonsaiReceiveAddress(
              accountUuid,
              allowReuse: allowReuse,
            );
      if (!ref.mounted || generation != _generation) return;
      // A successful miss means Rust no longer recognizes the SDK key. This
      // differs from a transient read failure, which preserves the last success.
      state = address == null ? const AsyncLoading() : AsyncData(address);
    } on BonsaiReuseConsentRequired catch (e, stack) {
      // Hide an address shown before it was paid: from now on it is shown
      // only with the user's consent.
      if (ref.mounted && generation == _generation) {
        state = AsyncError(e, stack);
      }
    } catch (e, stack) {
      if (ref.mounted && generation == _generation && !state.hasValue) {
        state = AsyncError(e, stack);
      }
    } finally {
      if (generation == _generation) {
        _reading = false;
        if (_pendingRead) {
          _pendingRead = false;
          unawaited(_reload(generation, prepare: false));
        }
      }
    }
  }
}
