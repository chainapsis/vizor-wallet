import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:zcash_wallet/src/features/onboarding/keystone/keystone_account_network.dart';
import 'package:zcash_wallet/src/rust/wallet/keystone.dart';

KeystoneAccountInfo _account(String ufvk) => KeystoneAccountInfo(
  name: 'Keystone',
  ufvk: ufvk,
  index: 0,
  seedFingerprint: Uint8List(4),
);

void main() {
  test('accepts a key for the wallet network', () {
    for (final (network, ufvk) in [
      ('main', 'uview1abc'),
      ('test', 'uviewtest1abc'),
      ('regtest', 'uviewregtest1abc'),
    ]) {
      expect(
        keystoneAccountsUseOtherNetwork([_account(ufvk)], network),
        isFalse,
        reason: network,
      );
    }
  });

  test('rejects a key for another network', () {
    for (final (network, ufvk) in [
      ('test', 'uview1abc'),
      ('main', 'uviewtest1abc'),
      ('test', 'uviewregtest1abc'),
    ]) {
      expect(
        keystoneAccountsUseOtherNetwork([_account(ufvk)], network),
        isTrue,
        reason: '$ufvk on $network',
      );
    }
  });

  test('leaves a key with an unknown prefix to the import step', () {
    expect(
      keystoneAccountsUseOtherNetwork([_account('not-a-key')], 'main'),
      isFalse,
    );
  });
}
