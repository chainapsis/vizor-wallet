import 'package:flutter_test/flutter_test.dart';
import 'package:zcash_wallet/src/features/receive/screens/hybrid_panel.dart';

void main() {
  test('hybrid payments preserve exact zatoshis', () {
    expect(hybridAmount('0.00000001'), BigInt.one);
    expect(hybridAmount('1.5'), BigInt.from(150000000));
    expect(hybridAmount('21000000'), BigInt.from(2100000000000000));
    for (final invalid in [
      '',
      '-1',
      '0',
      '1e2',
      '0.000000001',
      '21000000.00000001',
      '1,0',
    ]) {
      expect(hybridAmount(invalid), isNull);
    }
  });
}
