import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../app_bootstrap.dart';
import '../core/config/rpc_endpoint_config.dart';
import '../core/storage/app_secure_store.dart';
import '../rust/api/wallet.dart' as rust_wallet;

class RpcEndpointSaveException implements Exception {
  const RpcEndpointSaveException(this.cause);
  final Object cause;
}

Future<String> _getChainName(String url) =>
    rust_wallet.getLightwalletdChainName(lightwalletdUrl: url);

class RpcEndpointNotifier extends Notifier<RpcEndpointConfig> {
  RpcEndpointNotifier({this.getChainName = _getChainName});
  final Future<String> Function(String url) getChainName;
  static final _store = AppSecureStore.instance;

  @override
  RpcEndpointConfig build() =>
      ref.watch(appBootstrapProvider).rpcEndpointConfig;

  /// Updates the live config after the confirmed iOS discard wipes storage.
  void resetForFreshWallet() {
    state = defaultRpcEndpointConfig(kZcashDefaultNetworkName);
  }

  Future<void> setPreset(RpcEndpointPreset preset) async {
    if (preset.isAutomatic) {
      await setAutomatic();
      return;
    }
    final normalized = normalizeRpcEndpointUrl(
      preset.url,
      allowDefaultPort: true,
    );
    await _verifyNetwork(normalized);
    await _persist(
      state.copyWith(lightwalletdUrl: normalized, presetId: preset.id),
    );
  }

  Future<void> setAutomatic() async {
    final config = defaultRpcEndpointConfig(state.networkName);
    if (!isAutomaticRpcEndpointConfig(config)) {
      throw RpcEndpointFormatException(RpcEndpointIssue.automaticUnavailable);
    }
    await _persist(config);
  }

  Future<void> setCustom(String input) async {
    final normalized = normalizeRpcEndpointUrl(input, allowDefaultPort: true);
    await _verifyNetwork(normalized);
    await _persist(
      state.copyWith(
        lightwalletdUrl: normalized,
        presetId: kCustomRpcEndpointPresetId,
      ),
    );
  }

  Future<void> _persist(RpcEndpointConfig next) async {
    try {
      final effectivePresetId = next.effectivePresetId;
      if (effectivePresetId == kDefaultRpcEndpointPresetId) {
        await _store.delete(kRpcEndpointUrlKey);
        await _store.writePlain(kRpcEndpointPresetKey, effectivePresetId);
      } else {
        await _store.writePlain(
          kRpcEndpointUrlKey,
          next.normalizedLightwalletdUrl,
        );
        await _store.writePlain(kRpcEndpointPresetKey, effectivePresetId);
      }
    } catch (error) {
      throw RpcEndpointSaveException(error);
    }
    state = next;
  }

  Future<void> _verifyNetwork(String lightwalletdUrl) async {
    final chainName = await getChainName(lightwalletdUrl);
    if (chainName != state.networkName) {
      throw RpcEndpointNetworkMismatch(
        endpointNetwork: chainName,
        walletNetwork: state.networkName,
      );
    }
  }
}

final rpcEndpointProvider =
    NotifierProvider<RpcEndpointNotifier, RpcEndpointConfig>(
      RpcEndpointNotifier.new,
    );
