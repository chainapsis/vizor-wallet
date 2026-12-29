import 'package:flutter_test/flutter_test.dart';
import 'package:zcash_wallet/src/features/home/services/home_displayed_balance.dart';
import 'package:zcash_wallet/src/providers/sync_provider.dart';
import 'package:zcash_wallet/src/rust/api/sync.dart' as rust_sync;

void main() {
  final sync = SyncState(
    accountUuid: 'account-1',
    hasBalanceData: true,
    ironwoodBalance: BigInt.from(40),
    ironwoodPendingBalance: BigInt.from(2),
    ironwoodLockedBalance: BigInt.from(8),
    orchardBalance: BigInt.from(200),
    orchardLockedBalance: BigInt.from(20),
    transparentBalance: BigInt.from(100),
    displayTotalBalance: BigInt.from(370),
  );

  test('is the shielded balance including locked notes, without transparent', () {
    expect(homeDisplayedBalance(sync, ironwoodOnly: false), BigInt.from(270));
  });

  test('is the Ironwood pool alone once Home shows only Ironwood', () {
    expect(homeDisplayedBalance(sync, ironwoodOnly: true), BigInt.from(50));
  });

  test('replaces raw Ironwood (including locked) when Vault homeHoldings is present', () {
    final withVaultMove = SyncState(
      accountUuid: 'account-1',
      hasBalanceData: true,
      ironwoodBalance: BigInt.from(40),
      ironwoodPendingBalance: BigInt.from(2),
      ironwoodLockedBalance: BigInt.from(8),
      orchardBalance: BigInt.from(200),
      orchardLockedBalance: BigInt.from(20),
      transparentBalance: BigInt.from(100),
      displayTotalBalance: BigInt.from(370),
      homeHoldings: rust_sync.VaultHomeBalance(
        ironwood: BigInt.from(46),
        quantumSafe: BigInt.from(3),
      ),
    );
    expect(
      homeDisplayedBalance(withVaultMove, ironwoodOnly: false),
      BigInt.from(266),
    );
    expect(
      homeDisplayedBalance(withVaultMove, ironwoodOnly: true),
      BigInt.from(46),
    );
  });
}
