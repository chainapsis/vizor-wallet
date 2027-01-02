import '../../../providers/account_models.dart';
import '../../ledger/ledger_capability.dart';

const kPaymentLinkBatchMinCount = 2;
const kPaymentLinkBatchMaxCount = 50;
const kPaymentLinkKeystoneBatchMaxCount = 30;

/// Vault funds the largest group in one transaction, one signing request.
/// Rust refuses a draft group Vault itself would refuse, with Vault's own
/// limits from the SDK (`validate_vault_payment_link_batch`); one note that
/// splits into four change outputs funds the largest group from either pool
/// (`the_largest_vault_gift_card_group_fits_four_change_outputs_from_either_pool`).
/// A group needing more notes than one request signs is refused with
/// `paymentLinkBatchVaultTooLarge`, as Keystone's can be.
const kPaymentLinkVaultBatchMaxCount = kPaymentLinkBatchMaxCount;

/// The most cards that one transaction from an account's new keys funds
/// (`MOST_PAYMENTS` in `rust/src/wallet/sync/key_switch.rs`).
const kPaymentLinkNewKeysBatchMaxCount = 4;

/// The largest group that an account with this [signer], null for software,
/// funds in one transaction. From NU9 on ([newKeys]) every account pays from
/// its new keys.
int paymentLinkBatchMaxCount(
  HardwareSignerKind? signer, {
  required bool newKeys,
}) => switch (signer) {
  HardwareSignerKind.unavailable => 0,
  _ when newKeys => kPaymentLinkNewKeysBatchMaxCount,
  HardwareSignerKind.keystone => kPaymentLinkKeystoneBatchMaxCount,
  HardwareSignerKind.ledger => kLedgerMaxExternalShieldedOutputs,
  HardwareSignerKind.vault => kPaymentLinkVaultBatchMaxCount,
  null => kPaymentLinkBatchMaxCount,
};
