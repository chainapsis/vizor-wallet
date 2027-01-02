import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/config/network_config.dart';
import '../../../core/storage/wallet_paths.dart';
import '../../../providers/account_provider.dart';
import '../../../providers/rpc_endpoint_provider.dart';
import '../../../providers/sync_provider.dart';
import '../../../rust/api/vault.dart' as vault;

final vaultShieldedKeysMissingProvider = FutureProvider.autoDispose
    .family<bool, String>((ref, uuid) async {
      final network = ref.watch(
        rpcEndpointProvider.select((s) => s.networkName),
      );
      if (network != ZcashNetwork.testnet.name) return false;
      return vault.vaultNewKeysMissing(
        dbPath: await getWalletDbPath(),
        network: network,
        accountUuid: uuid,
      );
    });

/// A public Quantum-Safe receiver says nothing about the shielded keys.
/// While the profile is loading, Home must not offer a switch prematurely.
final vaultNewKeysMissingProvider = Provider.autoDispose<bool?>((ref) {
  final account = ref.watch(
    accountProvider.select((state) => state.value?.activeAccount),
  );
  if (account == null || !account.isVaultSigner) return false;
  final upgraded = ref.watch(
    syncProvider.select(
      (state) =>
          (state.value ?? SyncState()).scopedToAccount(account.uuid).oldKeys !=
          null,
    ),
  );
  if (!upgraded) return false;
  final missing = ref.watch(vaultShieldedKeysMissingProvider(account.uuid));
  // Keep the last answer through refresh. A failed first read must leave
  // the ordinary old-keys migration available on Home.
  return missing.value ?? (missing.hasError ? false : null);
});
