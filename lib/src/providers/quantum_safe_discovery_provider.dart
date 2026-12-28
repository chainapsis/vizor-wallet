import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/storage/linux_keyring_coordinator.dart';
import '../core/storage/linux_secret_operation_guard.dart';
import '../core/storage/wallet_paths.dart';
import '../features/ledger/ledger_capability.dart';
import '../features/ledger/services/ledger_bonsai_ble.dart';
import '../features/quantum_safe/quantum_safe_hardware.dart';
import '../features/send/services/quantum_safe_operation_lifecycle.dart';
import '../rust/api/ledger.dart' as rust_ledger;
import '../features/quantum_safe/post_quantum_native.dart' as rust_sync;
import 'account_provider.dart';
import 'enhance_pir_provider.dart';
import 'app_security_provider.dart';
import 'rpc_endpoint_failover_provider.dart';
import 'rpc_endpoint_provider.dart';

final quantumSafeWalletDbPathProvider = Provider<Future<String> Function()>(
  (_) => getWalletDbPath,
);

final quantumSafeDiscoveryProvider = Provider(QuantumSafeDiscovery.new);

/// Successful foreground provisioning/discovery may publish a new native receiver.
class QuantumSafeDiscoveryRevision extends Notifier<int> {
  @override
  int build() => 0;
  void updated() => state++;
}

final quantumSafeDiscoveryRevisionProvider =
    NotifierProvider<QuantumSafeDiscoveryRevision, int>(
      QuantumSafeDiscoveryRevision.new,
    );

class VaultQuantumSafeKeyRequired implements Exception {
  const VaultQuantumSafeKeyRequired();
}

/// Discovery for a Keystone account stopped for receiver keys only the device
/// can provide. See `shareKeystoneBonsaiKeys`.
class KeystoneBonsaiKeysNeeded implements Exception {
  const KeystoneBonsaiKeysNeeded();

  @override
  String toString() => 'Share Quantum-Safe keys from the Keystone.'; // l10n-ignore: internal error
}

/// A device review requires a fresh action in Receive or Send.
enum HardwareKeyPolicy { storedOnly, userInitiated }

/// Share key provisioning when foreground sync, Receive and Send overlap.
class QuantumSafeDiscovery {
  QuantumSafeDiscovery(this.ref);

  final Ref ref;
  final _inFlight = <(String, int, String, String, bool), Future<void>>{};

  // Rust asks the public index or the private query server by the setting in
  // effect. While that changes, nothing starts, joins an existing operation or
  // refills keys, so a public query can't follow the choice of private ones.
  bool get _settingChanging =>
      ref.read(enhancePirTransitionProvider) == EnhancePirTransition.changing;

  StateError _paused() => StateError(
    'Quantum-Safe discovery is paused while Private queries changes.',
  );

  Future<void> refresh(
    String accountUuid, {
    HardwareKeyPolicy policy = HardwareKeyPolicy.storedOnly,
  }) {
    if (_settingChanging) return Future.error(_paused());
    rust_sync.ensurePostQuantumBackendAvailable();
    final store = ref.read(linuxSecretOperationStoreProvider);
    final generation = store.authenticationGeneration;
    final config = ref.read(rpcEndpointProvider);
    final key = (
      accountUuid,
      generation,
      config.networkName,
      config.normalizedLightwalletdUrl,
      policy == HardwareKeyPolicy.userInitiated ||
          ref.read(accountProvider).value?.activeAccount?.isLedger != true,
    );
    return _inFlight.putIfAbsent(
      key,
      () => ref
          .read(quantumSafeOperationLifecycleProvider)
          .run(() => _refresh(accountUuid, generation, policy))
          .whenComplete(() {
            _inFlight.remove(key);
          }),
    );
  }

  Future<void> _refresh(
    String accountUuid,
    int generation,
    HardwareKeyPolicy policy,
  ) async {
    final store = ref.read(linuxSecretOperationStoreProvider);
    bool current() =>
        ref.mounted &&
        store.isAuthenticationGenerationCurrent(generation) &&
        !ref.read(appSecurityProvider).requiresUnlock &&
        ref.read(accountProvider).value?.activeAccountUuid == accountUuid &&
        quantumSafeAccountSupported(
          ref.read(accountProvider).value?.activeAccount,
          ref.read(bonsaiHardwareEnabledProvider),
          networkName: ref.read(rpcEndpointProvider).networkName,
        );
    void check() {
      if (!current()) {
        throw StateError('Unlock the wallet to discover Quantum-Safe funds.');
      }
      if (_settingChanging) throw _paused();
    }

    check();
    final endpoint = await ref
        .read(rpcEndpointFailoverProvider.notifier)
        .ensureReady();
    check();
    void checkEndpoint() {
      check();
      final live = ref.read(rpcEndpointFailoverProvider).current;
      if (live.networkName != endpoint.networkName ||
          live.normalizedLightwalletdUrl !=
              endpoint.normalizedLightwalletdUrl) {
        throw StateError('Quantum-Safe endpoint changed during discovery.');
      }
    }

    final path = await ref.read(quantumSafeWalletDbPathProvider)();
    checkEndpoint();
    // Discovery can check receipts and spends with the stored public keys.
    // Only an uncovered key range needs a signer, even after a cold start.
    final ready = await rust_sync.refreshBonsaiAccount(
      dbPath: path,
      network: endpoint.networkName,
      lightwalletdUrl: endpoint.normalizedLightwalletdUrl,
      accountUuid: accountUuid,
    );
    checkEndpoint();
    if (!ready &&
        ref.read(accountProvider).value?.activeAccount?.isVaultSigner == true) {
      throw const VaultQuantumSafeKeyRequired();
    }
    if (ref.read(accountProvider).value?.activeAccount?.isLedger == true) {
      // Background discovery can consume stored public keys only.
      if (ready) {
        ref.read(quantumSafeDiscoveryRevisionProvider.notifier).updated();
      }
      if (ready || policy == HardwareKeyPolicy.storedOnly) return;
      final completed = await ref.read(ledgerBonsaiTransportProvider).run(
        accountUuid,
        (version, ble) {
          checkEndpoint();
          if (!ledgerCanRequestBonsaiKey(version)) {
            throw const LedgerBonsaiUpdateRequired();
          }
          return ble == null
              ? rust_ledger.ledgerBonsaiRefresh(
                  dbPath: path,
                  network: endpoint.networkName,
                  lightwalletdUrl: endpoint.normalizedLightwalletdUrl,
                  accountUuid: accountUuid,
                  appVersion: version,
                )
              : rust_ledger.ledgerMobileBonsaiRefresh(
                  exchange: ble.exchange,
                  dbPath: path,
                  network: endpoint.networkName,
                  lightwalletdUrl: endpoint.normalizedLightwalletdUrl,
                  accountUuid: accountUuid,
                  appVersion: version,
                );
        },
        discovery: true,
      );
      checkEndpoint();
      if (!completed) throw StateError('Bonsai key refill is incomplete.');
      return;
    }
    if (!ready &&
        ref.read(accountProvider).value?.activeAccount?.isKeystone == true) {
      throw const KeystoneBonsaiKeysNeeded();
    }
    if (!ready) {
      final guard = LinuxSecretOperationGuard(
        store: ref.read(linuxSecretOperationStoreProvider),
        coordinator: ref.read(linuxKeyringCoordinatorProvider),
        isRequestCurrent: current,
        readAccounts: () => ref.read(accountProvider).value,
        accountUuid: accountUuid,
      );
      if (Platform.isMacOS && !guard.enabled) {
        checkEndpoint();
        final password = ref
            .read(appSecurityProvider.notifier)
            .requireSessionPasswordForNativeSecretUse();
        final completed = await rust_sync.refreshBonsaiAccount(
          dbPath: path,
          network: endpoint.networkName,
          lightwalletdUrl: endpoint.normalizedLightwalletdUrl,
          accountUuid: accountUuid,
          password: password,
        );
        if (!completed) throw StateError('Bonsai key refill is incomplete.');
      } else {
        final bytes = await ref
            .read(accountProvider.notifier)
            .getMnemonicBytesForAccount(accountUuid);
        try {
          guard.check();
          checkEndpoint();
          if (bytes == null || bytes.isEmpty) {
            throw StateError(
              'Unlock the wallet to discover Quantum-Safe funds.',
            );
          }
          final completed = await rust_sync.refreshBonsaiAccount(
            dbPath: path,
            network: endpoint.networkName,
            lightwalletdUrl: endpoint.normalizedLightwalletdUrl,
            accountUuid: accountUuid,
            mnemonicBytes: bytes,
          );
          if (!completed) throw StateError('Bonsai key refill is incomplete.');
        } finally {
          bytes?.fillRange(0, bytes.length, 0);
        }
      }
      checkEndpoint();
    }
    ref.read(quantumSafeDiscoveryRevisionProvider.notifier).updated();
  }
}
