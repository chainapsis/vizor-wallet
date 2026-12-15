import '../../../providers/sync_provider.dart';
import 'transparent_balance_display.dart';

/// The balance Home's card shows for an account: its shielded holdings, or
/// the Ironwood pool alone once a migration is running or complete
/// ([ironwoodOnly]).
///
/// Transparent funds and funds a pending transaction holds are not part of
/// it; [homeDisplayedTotalBalance] adds the other pools.
BigInt homeDisplayedBalance(SyncState sync, {required bool ironwoodOnly}) =>
    ironwoodOnly
    ? sync.displayIronwoodBalance + sync.displayIronwoodPendingBalance
    : sync.displayShieldedBalance;

// TODO(bonsai-merge): owners to choose the Home balance headline (shielded only vs total).
/// The total Home's card shows: [homeDisplayedBalance] plus the transparent
/// amount Home names and the Quantum-Safe total when it is known. An unknown
/// amount adds nothing. The desktop sidebar shows this same value, so the two
/// cannot disagree.
BigInt homeDisplayedTotalBalance(
  SyncState sync, {
  required bool ironwoodOnly,
  BigInt? quantumSafeTotal,
}) =>
    homeDisplayedBalance(sync, ironwoodOnly: ironwoodOnly) +
    (TransparentBalanceDisplay.of(sync).amount ?? BigInt.zero) +
    (quantumSafeTotal ?? BigInt.zero);
