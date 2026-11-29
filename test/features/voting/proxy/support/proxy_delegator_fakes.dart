import 'package:zcash_wallet/src/rust/api/proxy_delegator.dart' as rust;
import 'package:zcash_wallet/src/rust/third_party/zcash_voting/wire.dart'
    as rust_wire;

/// A fake of zcash_voting's delegator calls that the client tests reach:
/// it records what each call was given and answers from fields tests set.
class FakeProxyDelegatorRust {
  /// Availability's answer for the proof it is given; throwing is allowed.
  rust_wire.ProxyAvailability Function(rust_wire.GovNullifierProof proof)
  availabilityFor = (_) => const rust_wire.ProxyAvailability(
    kind: rust_wire.ProxyAvailabilityKind.available,
    usedElsewhere: false,
  );

  /// What each availability call was given.
  final availabilityCalls =
      <({rust.ApiProxyChainAnswers chain, rust_wire.GovNullifierProof proof})>[];

  /// The committed request, with the verdicts, roster and hotkey it came
  /// with.
  ({
    rust_wire.ProxyAllocationRequest request,
    List<rust_wire.DelegateCheck> checks,
    List<int> roster,
    List<int> hotkeySecret,
  })?
  committed;

  Future<rust_wire.ProxyAvailability> availability({
    required rust.ApiProxyChainAnswers chain,
    required rust_wire.GovNullifierProof govNullifiers,
  }) async {
    availabilityCalls.add((chain: chain, proof: govNullifiers));
    return availabilityFor(govNullifiers);
  }

  Future<void> commit({
    required rust_wire.ProxyAllocationRequest request,
    required List<rust_wire.DelegateCheck> checks,
    required List<int> roster,
    required List<int> hotkeySecret,
  }) async {
    committed = (
      request: request,
      checks: checks,
      roster: roster,
      hotkeySecret: hotkeySecret,
    );
  }
}
