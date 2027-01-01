import '../../core/l10n/l10n.dart';
import '../../core/widgets/app_icon.dart';
import '../../rust/api/sync.dart' as rust_sync;

enum VaultBalance {
  shielded(AppIcons.shieldKeyhole),
  transparent(AppIcons.transparentBalance),
  sapling(AppIcons.shieldKeyhole),
  vault(AppIcons.postQuantum);

  const VaultBalance(this.icon);
  final String icon;

  String pool(AppLocalizations l10n) => switch (this) {
    shielded => l10n.poolShielded,
    transparent => l10n.poolTransparent,
    sapling => 'Sapling', // l10n-ignore: product name
    vault => l10n.poolQuantumSafe,
  };

  String nameForReceipt(AppLocalizations l10n) => switch (this) {
    shielded => l10n.commonShieldedBalance,
    transparent => l10n.activityBalanceTransparent,
    sapling => l10n.activityBalanceSapling,
    vault => l10n.quantumSafeStorageTitle,
  };

  String fromLabel(AppLocalizations l10n) => switch (this) {
    shielded => l10n.activityBalanceFromShielded,
    transparent => l10n.activityBalanceFromTransparent,
    sapling => l10n.activityBalanceSapling,
    vault => l10n.activityBalanceFromVault,
  };
}

/// Rust establishes same-account ownership. For a vault transfer the kind
/// identifies the vault side and activityPool identifies the other balance.
enum VaultActivity {
  shieldedDeposit(VaultBalance.shielded, VaultBalance.vault),
  transparentDeposit(VaultBalance.transparent, VaultBalance.vault),
  saplingDeposit(VaultBalance.sapling, VaultBalance.vault),
  shieldedWithdrawal(VaultBalance.vault, VaultBalance.shielded),
  transparentWithdrawal(VaultBalance.vault, VaultBalance.transparent);

  const VaultActivity(this.from, this.to);
  final VaultBalance from;
  final VaultBalance to;

  static VaultActivity? forTransaction(rust_sync.TransactionInfo? tx) =>
      switch ((tx?.txKind, tx?.activityPool)) {
        ('vault_deposit', 'ironwood') => shieldedDeposit,
        ('vault_deposit', 'transparent') => transparentDeposit,
        ('vault_deposit', 'sapling') => saplingDeposit,
        ('vault_withdrawal', 'ironwood') => shieldedWithdrawal,
        ('vault_withdrawal', 'transparent') => transparentWithdrawal,
        _ => null,
      };

  String direction(AppLocalizations l10n) =>
      '${from.pool(l10n)} → ${to.pool(l10n)}';

  String title(
    AppLocalizations l10n, {
    required bool failed,
    required bool pending,
    bool receipt = false,
  }) {
    if (to == VaultBalance.vault) {
      if (failed) return l10n.activityVaultDepositFailed;
      if (pending) return l10n.activityVaultDepositing;
      return receipt
          ? l10n.activityVaultDepositReceipt
          : l10n.activityVaultDeposited;
    }
    if (failed) return l10n.activityVaultWithdrawalFailed;
    if (pending) return l10n.activityVaultWithdrawing;
    return receipt
        ? l10n.activityVaultWithdrawalReceipt
        : l10n.activityVaultWithdrawn;
  }
}
