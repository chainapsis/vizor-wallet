import 'package:flutter_test/flutter_test.dart';
import 'package:zcash_wallet/src/features/send/widgets/quantum_safe_funding_control.dart';

void main() {
  SendFunding funding({
    bool pqRecipient = true,
    int notes = 0,
    int cached = 0,
    int pq = 0,
    int legacy = 0,
    String? choice,
  }) => sendFunding(
    pqRecipient: pqRecipient,
    shielded: BigInt.from(notes),
    cachedIronwood: BigInt.from(cached),
    quantumSafe: BigInt.from(pq),
    transparent: BigInt.from(legacy),
    choice: choice,
  );

  test('legacy alone only offers public funding for a PQ recipient', () {
    expect(funding(legacy: 1), (pool: 'quantum_safe', canChoose: false));
    expect(funding(pqRecipient: false, legacy: 1), (
      pool: null,
      canChoose: false,
    ));
  });

  test('recipient sets the default when both families can pay', () {
    expect(funding(notes: 1, pq: 1), (pool: 'quantum_safe', canChoose: true));
    expect(funding(notes: 1, legacy: 1, choice: 'ironwood'), (
      pool: 'ironwood',
      canChoose: true,
    ));
    expect(funding(pqRecipient: false, notes: 1, pq: 1), (
      pool: 'ironwood',
      canChoose: true,
    ));
  });

  test('only a currently spendable pool can override cached notes', () {
    expect(funding(cached: 1), (pool: 'ironwood', canChoose: false));
    expect(funding(cached: 1, pq: 1, choice: 'ironwood'), (
      pool: 'quantum_safe',
      canChoose: false,
    ));
    expect(funding(notes: 1, choice: 'quantum_safe'), (
      pool: 'ironwood',
      canChoose: false,
    ));
  });
}
