import '../../../core/config/network_config.dart';
import '../../../core/l10n/l10n.dart';
import '../../../providers/sync_provider.dart';
import '../../../rust/api/sync.dart' as rust_sync;
import '../../activity/transaction_completeness.dart';

/// Home's transparent balance: the current amount, a last-known amount marked
/// as such, an explicit unavailable state, or a stopped private recovery with
/// what the user can do about it. Unknown funds never read as 0.
class TransparentBalanceDisplay {
  const TransparentBalanceDisplay._(
    this.amount,
    this.authority, [
    this.stop,
    this.catchingUp = false,
  ]);

  factory TransparentBalanceDisplay.of(SyncState sync) {
    return switch (sync.transparentAuthority) {
      // Funds a pending spend holds stay in the row, as in the total.
      rust_sync.TransparentBalanceAuthority.current =>
        TransparentBalanceDisplay._(
          sync.homeBalances.transparent,
          rust_sync.TransparentBalanceAuthority.current,
          null,
          sync.shieldTransparentCatchingUp,
        ),
      rust_sync.TransparentBalanceAuthority.lastKnown =>
        TransparentBalanceDisplay._(
          sync.homeBalances.transparent,
          rust_sync.TransparentBalanceAuthority.lastKnown,
        ),
      rust_sync.TransparentBalanceAuthority.unavailable =>
        const TransparentBalanceDisplay._(
          null,
          rust_sync.TransparentBalanceAuthority.unavailable,
        ),
      rust_sync.TransparentBalanceAuthority.stopped =>
        TransparentBalanceDisplay._(
          sync.homeBalances.transparent,
          rust_sync.TransparentBalanceAuthority.stopped,
          sync.transparentStop,
        ),
    };
  }

  /// The amount to show, or null when it is unknown. Only a `current` amount
  /// is spendable.
  final BigInt? amount;
  final rust_sync.TransparentBalanceAuthority authority;

  /// Why private recovery stopped, when [authority] is `stopped`.
  final rust_sync.TransparentStopReason? stop;

  /// Whether a `current` amount waits only for Vizor to see it still unspent
  /// at the latest block before it can be shielded.
  final bool catchingUp;

  /// Whether Home shows the transparent row. An unknown balance or a stopped
  /// recovery is shown so the user sees that transparent funds are
  /// unavailable.
  bool get visible => switch (authority) {
    rust_sync.TransparentBalanceAuthority.unavailable ||
    rust_sync.TransparentBalanceAuthority.stopped => true,
    _ => (amount ?? BigInt.zero) > BigInt.zero,
  };

  /// Row text, with [format] rendering a known amount.
  String text(AppLocalizations l10n, String Function(BigInt) format) =>
      switch (authority) {
        rust_sync.TransparentBalanceAuthority.current => format(amount!),
        rust_sync.TransparentBalanceAuthority.lastKnown =>
          l10n.homeTransparentLastKnown(format(amount ?? BigInt.zero)),
        rust_sync.TransparentBalanceAuthority.unavailable =>
          l10n.homeTransparentUnavailable,
        rust_sync.TransparentBalanceAuthority.stopped => switch (amount) {
          final amount? => l10n.homeTransparentLastKnownStopped(format(amount)),
          null => l10n.homeTransparentRecoveryStopped,
        },
      };

  /// Only a known amount takes the currency ticker. A status stands alone.
  String textWithTicker(AppLocalizations l10n, String Function(BigInt) format) {
    final label = text(l10n, format);
    return amount == null ? label : '$label $kZcashDefaultCurrencyTicker';
  }

  /// Why recovery stopped and what the user can do about it, why Shield is
  /// waiting, or null when neither applies.
  String? hint(AppLocalizations l10n) => switch (stop) {
    final stop? => transparentStopHint(l10n, stop),
    null => catchingUp ? l10n.homeTransparentCatchingUp : null,
  };
}
