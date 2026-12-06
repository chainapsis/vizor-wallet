import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/storage/linux_keyring_coordinator.dart';
import '../core/storage/linux_secret_operation_guard.dart';
import '../core/storage/wallet_paths.dart';
import '../features/send/services/quantum_safe_operation_lifecycle.dart';
import '../rust/api/sync.dart' as rust_sync;
import 'account_provider.dart';
import 'app_security_provider.dart';
import 'rpc_endpoint_failover_provider.dart';

final quantumSafeDiscoveryProvider = Provider(QuantumSafeDiscovery.new);

/// Share key provisioning when foreground sync, Receive and Send overlap.
class QuantumSafeDiscovery {
  QuantumSafeDiscovery(this.ref);

  final Ref ref;
  final _inFlight = <String, Future<void>>{};

  Future<void> refresh(String accountUuid) => _inFlight.putIfAbsent(
    accountUuid,
    () => ref
        .read(quantumSafeOperationLifecycleProvider)
        .run(() => _refresh(accountUuid))
        .whenComplete(() {
          _inFlight.remove(accountUuid);
        }),
  );

  Future<void> _refresh(String accountUuid) async {
    final endpoint = await ref
        .read(rpcEndpointFailoverProvider.notifier)
        .ensureReady();
    final path = await getWalletDbPath();
    final ready = await rust_sync.refreshBonsaiAccount(
      dbPath: path,
      network: endpoint.networkName,
      lightwalletdUrl: endpoint.normalizedLightwalletdUrl,
      accountUuid: accountUuid,
    );
    if (!ready) {
      if (!ref.mounted ||
          ref.read(appSecurityProvider).requiresUnlock ||
          ref.read(accountProvider).value?.activeAccountUuid != accountUuid) {
        throw StateError('Unlock the wallet to discover Quantum-Safe funds.');
      }
      final guard = LinuxSecretOperationGuard(
        store: ref.read(linuxSecretOperationStoreProvider),
        coordinator: ref.read(linuxKeyringCoordinatorProvider),
        isRequestCurrent: () =>
            ref.mounted && !ref.read(appSecurityProvider).requiresUnlock,
        readAccounts: () => ref.read(accountProvider).value,
        accountUuid: accountUuid,
      );
      if (Platform.isMacOS && !guard.enabled) {
        final password = ref
            .read(appSecurityProvider.notifier)
            .requireSessionPasswordForNativeSecretUse();
        await rust_sync.refreshBonsaiAccount(
          dbPath: path,
          network: endpoint.networkName,
          lightwalletdUrl: endpoint.normalizedLightwalletdUrl,
          accountUuid: accountUuid,
          password: password,
        );
      } else {
        final bytes = await ref
            .read(accountProvider.notifier)
            .getMnemonicBytesForAccount(accountUuid);
        try {
          guard.check();
          if (bytes == null || bytes.isEmpty) {
            throw StateError(
              'Unlock the wallet to discover Quantum-Safe funds.',
            );
          }
          await rust_sync.refreshBonsaiAccount(
            dbPath: path,
            network: endpoint.networkName,
            lightwalletdUrl: endpoint.normalizedLightwalletdUrl,
            accountUuid: accountUuid,
            mnemonicBytes: bytes,
          );
        } finally {
          bytes?.fillRange(0, bytes.length, 0);
        }
      }
    }
  }
}
