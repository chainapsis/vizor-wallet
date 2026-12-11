import 'dart:async';
import 'dart:math' as math;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../rust/api/wallet.dart' as rust_wallet;
import 'block_spacing_provider.dart';
import 'chain_upgrade_provider.dart';
import 'rpc_endpoint_failover_provider.dart';
import 'sync_provider.dart';

/// Read the next scheduled upgrade after NU7 from Rust's consensus table.
/// NU8 is the sole post-NU7 upgrade in this SDK. Dart carries no height/branch ID.
final postQuantumScheduleProvider = Provider<int?>((ref) {
  final network = ref.watch(
    rpcEndpointFailoverProvider.select((s) => s.current.networkName),
  );
  final nu7 = ref.watch(blockSpacingProvider).nu7ActivationHeight;
  if (nu7 == null) return null;
  try {
    return rust_wallet
        .getNetworkUpgradeWindow(network: network, tipHeight: BigInt.from(nu7))
        ?.nextActivationHeight
        .toInt();
  } catch (_) {
    return null;
  }
});

/// Endpoint-scoped fallback for a server-advertised, already-active NU8.
/// No Ironwood 'active seen' cache and no tip+1 transaction-target shortcut.
final postQuantumRuntimeActiveProvider = FutureProvider.autoDispose<bool>((
  ref,
) async {
  final endpoint = ref.watch(
    rpcEndpointFailoverProvider.select((s) => s.current),
  );
  final timer = Timer(const Duration(minutes: 1), ref.invalidateSelf);
  ref.onDispose(timer.cancel);
  final status = await ref.watch(chainUpgradeStatusGetterProvider)(
    lightwalletdUrl: endpoint.normalizedLightwalletdUrl,
    network: endpoint.networkName,
  );
  return status.endpointMatchesNetwork &&
      status.lightwalletdUpgradeName.toUpperCase() == 'NU8' &&
      status.lightwalletdUpgradeHeight > BigInt.zero &&
      status.tipHeight >= status.lightwalletdUpgradeHeight;
});
final postQuantumActiveProvider = Provider<bool>((ref) {
  final activation = ref.watch(postQuantumScheduleProvider);
  final tip = ref.watch(
    syncProvider.select(
      (s) =>
          math.max(s.value?.chainTipHeight ?? 0, s.value?.scannedHeight ?? 0),
    ),
  );
  if (activation != null) return tip >= activation;
  return ref.watch(postQuantumRuntimeActiveProvider).value ?? false;
});
