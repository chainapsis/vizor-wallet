import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/formatting/zec_amount.dart';
import '../../../core/l10n/l10n.dart';
import '../../../core/privacy/privacy_mask.dart';
import '../../../providers/sync_provider.dart';
import '../../migration/models/pool_crossing.dart';
import '../../migration/providers/ironwood_migration_announcement_provider.dart';

/// What a swap or payment that sends ZEC can spend ([spendable]), what an
/// ordinary one could ([ordinary]), and what either could after a key switch
/// ([afterKeySwitch], zero if the account needs none).
typedef SwapFundingBalance = ({
  BigInt spendable,
  BigInt ordinary,
  BigInt afterKeySwitch,
});

/// [SwapFundingBalance] for an account. A swap with a one-time refund address
/// is funded from Ironwood notes only, so its change can carry the refund
/// memo; any other swap can spend
/// [ironwoodMigrationAwareDisplaySpendableProvider]. Both pay a transparent
/// address, which takes new keys from NU9 on.
final swapFundingBalanceProvider = Provider.autoDispose
    .family<SwapFundingBalance, ({String? accountUuid, bool oneTimeRefund})>((
      ref,
      key,
    ) {
      final ordinary = ref.watch(
        ironwoodMigrationAwareDisplaySpendableProvider(key.accountUuid),
      );
      final (ironwood, oldKeys, afterKeySwitch) = ref.watch(
        syncProvider.select((value) {
          final sync = (value.value ?? SyncState()).scopedToAccount(
            key.accountUuid,
          );
          return (
            sync.displayIronwoodBalance,
            sync.oldKeys?.spendable,
            PoolCrossing.spendableAfterKeySwitch(sync),
          );
        }),
      );
      if (oldKeys != null) {
        final newKeys = ironwood > oldKeys ? ironwood - oldKeys : BigInt.zero;
        return (
          spendable: newKeys,
          ordinary: newKeys,
          afterKeySwitch: afterKeySwitch,
        );
      }
      return (
        spendable: key.oneTimeRefund ? ironwood : ordinary,
        ordinary: ordinary,
        afterKeySwitch: BigInt.zero,
      );
    });

/// Why ZEC that `exceeds` the balance can't fund this swap, when a key switch
/// would help, or when only its Ironwood-only funding is short and an ordinary
/// swap would have had enough. Null otherwise, where "Not enough ZEC" says it.
/// The balance is masked when [privacyModeEnabled]. Show it without a line
/// limit, so large text can't hide the balance.
String? swapIronwoodOnlyShortfallMessage(
  AppLocalizations l10n,
  SwapFundingBalance balance,
  bool Function(BigInt available) exceeds, {
  required bool payment,
  required bool privacyModeEnabled,
}) {
  if (!exceeds(balance.spendable)) return null;
  if (!exceeds(balance.afterKeySwitch)) return l10n.sendMigrateOldKeysFirst;
  if (exceeds(balance.ordinary)) return null;
  final amount = ZecAmount.fromZatoshi(
    balance.spendable,
  ).pretty(denomStyle: ZecDenomStyle.upper).toString();
  final shown = hideAmountIfPrivacyMode(
    amount,
    privacyModeEnabled: privacyModeEnabled,
  ).replaceAll(' ', ' ');
  return payment
      ? l10n.payIronwoodOnlyShortfall(shown)
      : l10n.swapIronwoodOnlyShortfall(shown);
}
