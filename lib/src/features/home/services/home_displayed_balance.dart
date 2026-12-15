import '../../../providers/sync_provider.dart';

/// The balance Home's card shows for an account: its shielded holdings, or
/// the Ironwood pool alone once a migration is running or complete
/// ([ironwoodOnly]).
///
/// Reserved notes remain owned. [homeDisplayedTotalBalance] adds the other pools.
BigInt homeDisplayedBalance(SyncState sync, {required bool ironwoodOnly}) =>
    ironwoodOnly
    ? sync.displayIronwoodBalance +
          sync.displayIronwoodPendingBalance +
          (sync.homeHoldings?.ironwoodLocked ?? BigInt.zero)
    : sync.displayShieldedBalance +
          (sync.homeHoldings?.shieldedLocked ?? BigInt.zero);

/// Accounts without a visible vault keep the Shielded headline.
/// Prefer the last complete account read over a mix of independent pool reads.
/// An unavailable first read renders a placeholder via SyncState.hasHomeTotal.
BigInt homeDisplayedTotalBalance(
  SyncState sync, {
  required bool ironwoodOnly,
  BigInt? quantumSafeTotal,
}) {
  final vault = sync.homeHoldings?.vault;
  if (quantumSafeTotal == null || vault == null) {
    return homeDisplayedBalance(sync, ironwoodOnly: ironwoodOnly);
  }
  return (ironwoodOnly ? vault.ironwoodOnly : vault.total) ?? BigInt.zero;
}
