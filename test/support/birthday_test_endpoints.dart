import 'package:zcash_wallet/src/core/config/rpc_endpoint_config.dart';
import 'package:zcash_wallet/src/providers/rpc_endpoint_failover_provider.dart';

/// Runs the production fallback wrapper without endpoint discovery or probes.
/// The action still calls the screen's metadata loader / height estimator.
class BirthdayTestEndpoints extends RpcEndpointFailoverNotifier {
  BirthdayTestEndpoints({this.fallback});

  final RpcEndpointConfig? fallback;
  final operations = <String>[];

  @override
  RpcEndpointFailoverState build() {
    final primary = defaultRpcEndpointConfig('main');
    return RpcEndpointFailoverState(
      primary: primary,
      current: primary,
      fallbackCandidates: [?fallback],
    );
  }

  @override
  Future<RpcEndpointConfig> ensureReady() async => state.current;

  @override
  Future<bool> maybeProbePrimary({bool force = false}) async => false;

  @override
  Future<bool> switchToFallbackFor(
    Object error, {
    RpcEndpointConfig? endpoint,
    required String operation,
    bool Function(Object error) shouldFallback =
        shouldFallbackFromLightwalletdError,
  }) async {
    operations.add(operation);
    if (fallback == null || !shouldFallback(error)) return false;
    state = state.copyWith(current: fallback);
    return true;
  }
}
