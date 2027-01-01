import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../core/config/network_config.dart';
import '../../../providers/rpc_endpoint_provider.dart';

bool showVaultImport(WidgetRef ref) =>
    ref.watch(vaultBetaProvider).value == true &&
    supportsVaultWalletNetwork(ref.watch(rpcEndpointProvider).networkName);

/// Only the import picker uses this preference. Existing Vault accounts must
/// keep working even if the preference is missing or the device loses it.
final vaultBetaProvider = AsyncNotifierProvider<VaultBeta, bool>(VaultBeta.new);

class VaultBeta extends AsyncNotifier<bool> {
  static const _key = 'vizor_vault_beta';

  @override
  Future<bool> build() async {
    try {
      return (await SharedPreferences.getInstance()).getBool(_key) ?? false;
    } catch (_) {
      return false;
    }
  }

  Future<void> enable() async {
    // Finish the initial read before publishing the opt-in.
    await future;
    if (!ref.mounted) return;
    state = const AsyncData(true);
    try {
      await (await SharedPreferences.getInstance()).setBool(_key, true);
    } catch (_) {
      // A storage failure still allows the beta for this session.
    }
  }
}
