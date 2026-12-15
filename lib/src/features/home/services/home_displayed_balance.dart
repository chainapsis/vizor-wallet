import '../../../providers/sync_provider.dart';

/// The balance Home's card shows for an account: its shielded holdings, or
/// the Ironwood pool alone once a migration is running or complete
/// ([ironwoodOnly]).
///
/// The desktop sidebar shows this same value, so the two cannot disagree.
/// Only self-transfers to the Vault can restore a reserved note here.
BigInt homeDisplayedBalance(SyncState sync, {required bool ironwoodOnly}) {
  final raw = sync.displayIronwoodBalance + sync.displayIronwoodPendingBalance;
  final ironwood = sync.homeHoldings?.ironwood ?? raw;
  return ironwoodOnly ? ironwood : sync.displayShieldedBalance - raw + ironwood;
}

// The primary figure and sidebar remain Shielded; public pools have their own rows.
BigInt homeDisplayedTotalBalance(
  SyncState sync, {
  required bool ironwoodOnly,
  BigInt? quantumSafeTotal,
}) => homeDisplayedBalance(sync, ironwoodOnly: ironwoodOnly);
