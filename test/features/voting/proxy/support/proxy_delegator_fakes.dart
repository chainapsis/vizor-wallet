import 'package:zcash_wallet/src/rust/api/proxy_delegator.dart' as rust;
import 'package:zcash_wallet/src/rust/third_party/zcash_voting/wire.dart'
    as rust_wire;

/// A fake of zcash_voting's delegator calls that the client tests reach:
/// it records what each call was given and answers from fields tests set.
class FakeProxyDelegatorRust {
  /// Availability's answer for the proof it is given; throwing is allowed.
  rust.ApiProxyAvailability Function(rust.ApiGovNullifierProof proof)
  availabilityFor = (_) => const rust.ApiProxyAvailability(
    kind: rust.ApiProxyAvailabilityKind.available,
    usedElsewhere: false,
  );

  /// What each availability call was given.
  final availabilityCalls =
      <({rust.ApiProxyChainAnswers chain, rust.ApiGovNullifierProof proof})>[];

  /// The committed request, with the verdicts and roster it came with.
  ({
    rust_wire.ProxyAllocationRequest request,
    List<rust_wire.DelegateCheck> checks,
    List<int> roster,
  })?
  committed;

  Future<rust.ApiProxyAvailability> availability({
    required rust.ApiProxyChainAnswers chain,
    required rust.ApiGovNullifierProof govNullifiers,
  }) async {
    availabilityCalls.add((chain: chain, proof: govNullifiers));
    return availabilityFor(govNullifiers);
  }

  Future<void> commit({
    required rust_wire.ProxyAllocationRequest request,
    required List<rust_wire.DelegateCheck> checks,
    required List<int> roster,
  }) async {
    committed = (request: request, checks: checks, roster: roster);
  }
}
