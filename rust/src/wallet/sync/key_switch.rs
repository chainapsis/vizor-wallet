//! An account's new keys after NU9, see `docs/key-switch.md` for the whole story.
//!
//! An account keeps its viewing key and gets a second one, whose addresses commit to a
//! Bonsai public key. A key switch moves the notes at old addresses to it, and payments
//! then spend the notes at new addresses. `rust/key_switch` builds and proves both. This
//! module picks the notes, reserves them like any other proposal, and stores and
//! broadcasts what was made.

mod ironwood;
mod keystone;
mod plan;
pub(super) mod sapling;
#[cfg(feature = "bonsai-regtest")]
pub(super) mod shield;
mod transfer;

use ::key_switch::{build::payment_fee, device::Device};
use orchard::keys::{FullViewingKey, Scope};
use secrecy::SecretVec;
use zcash_client_backend::{
    data_api::{
        wallet::input_selection::{LockFilter, LockedInputPolicy},
        Account as _, InputSource, MaxSpendMode, TargetValue, WalletRead,
    },
    wallet::ReceivedNote,
};
use zcash_client_sqlite::{AccountUuid, ReceivedNoteId};
use zcash_keys::{
    address::{Address, UnifiedAddress},
    keys::UnifiedSpendingKey,
};
use zcash_protocol::{
    consensus::{BlockHeight, NetworkUpgrade, Parameters},
    memo::{Memo, MemoBytes},
    ShieldedPool,
};

pub(crate) use keystone::{keys_request, store_keys};
pub(super) use transfer::{claim, Transfer};
pub(crate) use transfer::{finish, prepare_note_recovery, set_recovery_prompt, sign_request};

use super::{
    open_readonly_conn, open_wallet_db, open_wallet_db_for_read,
    pool_migration::{PoolMigrationBatch, PoolMigrationBatchProposal, PLAN_CHANGED},
    proposal_locks,
    tx_limits::format_tx_limit_exceeded_error,
    wallet_target_height, ProposalResult, SendMaxEstimateResult, WalletDatabase,
};
use crate::wallet::{
    confirmations_policy,
    db::with_wallet_db_write_lock,
    failure::{FailureCode, WalletFailure},
    keys::{hardware_signer_kind, parse_account_uuid, HardwareSignerKind},
    network::WalletNetwork,
};
use plan::PAYMENT_NOTES;
use transfer::Payment;

/// Dart shows its own copy for a message with "insufficient".
const INSUFFICIENT: &str = "Insufficient shielded balance to cover the payment and its fee";

type Note = ReceivedNote<ReceivedNoteId, orchard::Note>;

/// The app's name for the move from the old keys to the new ones, among its pool migrations.
pub(crate) const MIGRATION: &str = "old_keys_to_new_keys";

/// The largest transaction in bytes that nodes relay from NU9.
const RELAY_LIMIT: u32 = 320_000;

/// [`RELAY_LIMIT`], if `raw` is a transaction for NU9. The branch id follows the version and
/// the version group id.
pub(super) fn relay_limit(raw: &[u8]) -> Option<u32> {
    let nu9 = ::key_switch::config::CONSENSUS_BRANCH_ID.to_le_bytes();
    (raw.get(8..12) == Some(&nu9)).then_some(RELAY_LIMIT)
}

/// The viewing key of the new addresses of the software account that `usk` spends for, on a
/// network that has NU9. Storing it with a new account lets the first sync of a restored
/// wallet find the funds it had switched.
pub(crate) fn viewing_key_to_store(
    network: WalletNetwork,
    usk: &UnifiedSpendingKey,
) -> Result<Option<FullViewingKey>, String> {
    if network.activation_height(NetworkUpgrade::Nu9).is_none() {
        return Ok(None);
    }
    let device = Device::new(*usk.orchard())?;
    Ok(Some(device.profile().new_fvk().clone()))
}

/// Whether the wallet lacks the new keys of a software account on a network that has NU9. That
/// is an account made by an older version, see [`store_seed_keys`].
pub(crate) fn needs_seed(
    db_path: &str,
    network: WalletNetwork,
    account_uuid: &str,
) -> Result<bool, String> {
    if network.activation_height(NetworkUpgrade::Nu9).is_none() {
        return Ok(false);
    }
    let account = parse_account_uuid(account_uuid)?;
    let db = open_wallet_db_for_read(db_path, network)?;
    let owner = db.get_account(account).map_err(|e| e.to_string())?;
    let software = owner.is_some_and(|owner| signer(&owner).is_none());
    let known = db.get_switched_ironwood_keys().map_err(|e| e.to_string())?;
    Ok(software && !known.contains_key(&account))
}

/// Stores the new keys that a software account gets from its wallet's `seed`, if [`needs_seed`].
/// The next sync then finds what another device with the same seed has switched.
pub(crate) fn store_seed_keys(
    db_path: &str,
    network: WalletNetwork,
    account_uuid: &str,
    seed: &SecretVec<u8>,
) -> Result<(), String> {
    if !needs_seed(db_path, network, account_uuid)? {
        return Ok(());
    }
    let account = parse_account_uuid(account_uuid)?;
    let (device, _) = transfer::device(db_path, network, account, seed)?;
    with_wallet_db_write_lock("key_switch.store_seed_keys", || {
        open_wallet_db(db_path, network)?
            .set_switched_ironwood_key(account, device.profile().new_fvk())
            .map_err(|e| format!("Store the account's new keys: {e}"))
    })
}

/// Asks [`has_switched`] in a transaction that is already open.
pub(super) const HAS_SWITCHED: &str = "SELECT EXISTS(
    SELECT 1 FROM ironwood_received_notes rn
    JOIN accounts ON accounts.id = rn.account_id
    WHERE accounts.uuid = ?1 AND rn.switched_recipient IS NOT NULL
)";

/// Whether payments spend only funds at new addresses. From NU9 on nodes refuse any other
/// payment, so what is left at old addresses needs a key switch first.
pub(super) fn pays_from_new_keys(db_path: &str, network: WalletNetwork) -> Result<bool, String> {
    if network.activation_height(NetworkUpgrade::Nu9).is_none() {
        return Ok(false);
    }
    let db = open_wallet_db_for_read(db_path, network)?;
    Ok(target_height(&db, network)?.is_some())
}

/// Whether the account has received funds at its new addresses.
fn has_switched(
    db_path: &str,
    network: WalletNetwork,
    account: AccountUuid,
) -> Result<bool, String> {
    if network.activation_height(NetworkUpgrade::Nu9).is_none() {
        return Ok(false);
    }
    open_readonly_conn(db_path)?
        .query_row(HAS_SWITCHED, [account.expose_uuid()], |row| row.get(0))
        .map_err(|e| format!("Read the account's new keys: {e}"))
}

/// The address under the account's new keys that has the diversifier index of its receive
/// address `issued`. `None` as long as Receive shows `issued` itself: before NU9, for an
/// account whose new keys the wallet doesn't have, and until the funds at old addresses are
/// switched. A payment to a new address before that would leave the account with funds that
/// one send can't combine.
pub(crate) fn receive_address(
    db: &WalletDatabase,
    db_path: &str,
    network: WalletNetwork,
    account: AccountUuid,
    issued: &str,
) -> Result<Option<String>, String> {
    if target_height(db, network)?.is_none() {
        return Ok(None);
    }
    let keys = db.get_switched_ironwood_keys().map_err(|e| e.to_string())?;
    let Some(new) = keys.get(&account) else {
        return Ok(None);
    };
    if !has_switched(db_path, network, account)? && has_old_notes(db_path, account)? {
        return Ok(None);
    }
    let receiver = match Address::decode(&network, issued) {
        Some(Address::Unified(address)) => address.orchard().copied(),
        _ => None,
    };
    let account = db.get_account(account).map_err(|e| e.to_string())?;
    let index = (account.as_ref())
        .and_then(|account| account.ufvk()?.orchard())
        .zip(receiver)
        .and_then(|(old, receiver)| old.to_ivk(Scope::External).diversifier_index(&receiver))
        .ok_or("The receive address does not belong to the account")?;
    let receiver = new.address_at(index, Scope::External);
    let address = UnifiedAddress::from_receivers(Some(receiver), None, None, None, None);
    Ok(address.map(|address| address.encode(&network)))
}

/// Whether the account has unspent notes at old addresses.
fn has_old_notes(db_path: &str, account: AccountUuid) -> Result<bool, String> {
    open_readonly_conn(db_path)?
        .query_row(
            "SELECT EXISTS(
                 SELECT 1 FROM ironwood_received_notes rn
                 JOIN accounts ON accounts.id = rn.account_id
                 WHERE accounts.uuid = ?1 AND rn.value > 0 AND rn.switched_recipient IS NULL
                     AND rn.id NOT IN (
                         SELECT ironwood_received_note_id FROM ironwood_received_note_spends)
             ) OR EXISTS(
                 SELECT 1 FROM orchard_received_notes rn
                 JOIN accounts ON accounts.id = rn.account_id
                 WHERE accounts.uuid = ?1 AND rn.value > 0
                     AND rn.id NOT IN (
                         SELECT orchard_received_note_id FROM orchard_received_note_spends))",
            [account.expose_uuid()],
            |row| row.get(0),
        )
        .map_err(|e| format!("Read the account's old notes: {e}"))
}

/// Why the coins of a hardware account can't move to a shielded address from NU9 on.
pub(super) fn hardware_shielding_refusal() -> WalletFailure {
    WalletFailure::coded(
        FailureCode::HardwareShieldingAfterNu9,
        "From NU9 on a hardware wallet can't sign a move to a shielded address yet",
    )
}

/// The hardware wallet that signs for `account`, if one does.
fn signer(account: &zcash_client_sqlite::wallet::Account) -> Option<HardwareSignerKind> {
    hardware_signer_kind(account.source())
}

/// The account's spendable notes at old addresses in the Ironwood and the Orchard pool,
/// largest first, for a transaction at the returned height. `None` before NU9, and for a
/// hardware wallet that can't approve a key switch.
fn old_notes(
    db: &WalletDatabase,
    network: WalletNetwork,
    account: AccountUuid,
) -> Result<Option<(BlockHeight, [Vec<Note>; 2])>, String> {
    let Some(target) = target_height(db, network)? else {
        return Ok(None);
    };
    let owner = db.get_account(account).map_err(|e| e.to_string())?;
    let signer = owner.as_ref().and_then(signer);
    if !matches!(signer, None | Some(HardwareSignerKind::Keystone)) {
        return Ok(None);
    }
    let notes = db
        .select_spendable_notes(
            account,
            TargetValue::AllFunds(MaxSpendMode::MaxSpendable),
            &[ShieldedPool::Ironwood, ShieldedPool::Orchard],
            target.into(),
            confirmations_policy(),
            &[],
            LockFilter::Policy(&LockedInputPolicy::Exclude),
        )
        .map_err(|e| format!("Select notes for the key switch: {e}"))?;
    let pools = [notes.ironwood(), notes.orchard()];
    Ok(Some((
        target,
        pools.map(|notes| largest_first(notes.to_vec())),
    )))
}

/// The account's spendable notes at new addresses, largest first, for a transaction at the
/// returned height.
fn new_notes(
    db: &WalletDatabase,
    network: WalletNetwork,
    account: AccountUuid,
) -> Result<(BlockHeight, Vec<Note>), String> {
    let target = target_height(db, network)?.ok_or("The network is not at NU9")?;
    let notes = db
        .select_switched_ironwood_notes(
            account,
            target.into(),
            confirmations_policy(),
            &[],
            LockFilter::Policy(&LockedInputPolicy::Exclude),
        )
        .map_err(|e| format!("Select notes to pay with: {e}"))?;
    Ok((target, largest_first(notes)))
}

/// The height of the next block, if NU9 is active there.
pub(super) fn target_height(
    db: &WalletDatabase,
    network: WalletNetwork,
) -> Result<Option<BlockHeight>, String> {
    let target = wallet_target_height(db)?.map(BlockHeight::from);
    Ok(target.filter(|&target| network.is_nu_active(NetworkUpgrade::Nu9, target)))
}

/// Ties break on the note's place in the wallet, so the plan that the user reviewed and the
/// one that is built order the notes the same way.
fn largest_first(mut notes: Vec<Note>) -> Vec<Note> {
    notes.sort_by_key(|note| {
        (
            std::cmp::Reverse(note.note().value().inner()),
            *note.internal_note_id(),
        )
    });
    notes
}

fn values(notes: &[Note]) -> Vec<u64> {
    let values = notes.iter().map(|note| note.note().value().inner());
    values.collect()
}

fn plan(pools: &[Vec<Note>; 2]) -> Vec<plan::Batch> {
    let [ironwood, orchard] = pools;
    plan::key_switches(&values(ironwood), &values(orchard))
}

impl From<plan::Batch> for PoolMigrationBatch {
    fn from(batch: plan::Batch) -> Self {
        Self {
            input_zatoshi: batch.input,
            fee_zatoshi: batch.fee,
            note_count: (batch.ironwood + batch.orchard) as u32,
            public_zatoshi: batch.released,
            needs_note_recovery: batch.orchard > 0,
        }
    }
}

/// The key switches that move the account's spendable funds to its new keys now, in the
/// order they are sent.
pub(crate) fn get_plan(
    db_path: &str,
    network: WalletNetwork,
    account_uuid: &str,
) -> Result<Vec<PoolMigrationBatch>, String> {
    let db = open_wallet_db_for_read(db_path, network)?;
    let notes = old_notes(&db, network, parse_account_uuid(account_uuid)?)?;
    let batches = notes.map_or_else(Vec::new, |(_, pools)| plan(&pools));
    Ok(batches.into_iter().map(Into::into).collect())
}

/// Reserves the notes of the first key switch of the current plan for `execute_proposal`.
/// Fails with [`PLAN_CHANGED`] unless it still spends and pays what the user approved.
pub(crate) fn propose(
    db_path: &str,
    network: WalletNetwork,
    account_uuid: &str,
    send_flow_id: &str,
    approved_input_zatoshi: u64,
    approved_fee_zatoshi: u64,
) -> Result<PoolMigrationBatchProposal, String> {
    let account = parse_account_uuid(account_uuid)?;
    with_wallet_db_write_lock("key_switch.propose", || {
        proposal_locks::require_active_session()?;
        let mut db = open_wallet_db(db_path, network)?;
        let (target_height, mut pools) = old_notes(&db, network, account)?.ok_or(PLAN_CHANGED)?;
        let plan = plan(&pools);
        let approved = (approved_input_zatoshi, approved_fee_zatoshi);
        let batch = *(plan.first())
            .filter(|batch| (batch.input, batch.fee) == approved)
            .ok_or(PLAN_CHANGED)?;
        pools[0].truncate(batch.ironwood);
        pools[1].truncate(batch.orchard);
        let [ironwood, orchard] = pools;
        let transfer = Transfer {
            ironwood,
            orchard,
            ..Transfer::new(account, network, send_flow_id, target_height)
        };
        Ok(PoolMigrationBatchProposal {
            proposal_id: transfer.reserve(&mut db, db_path)?,
            batch: batch.into(),
            remaining_batches: plan.len() as u32 - 1,
        })
    })
}

/// The recipient of a payment from the new keys. NU9's Bonsai payments make only Ironwood
/// notes so far.
fn recipient(network: WalletNetwork, address: &str) -> Result<orchard::Address, WalletFailure> {
    let address = Address::decode(&network, address).ok_or("Bad address")?;
    let receiver = match address {
        Address::Unified(address) => address.orchard().copied(),
        _ => None,
    };
    receiver.ok_or_else(shielded_recipient_only)
}

/// Why an address without an Ironwood receiver can't be paid from new keys.
pub(super) fn shielded_recipient_only() -> WalletFailure {
    WalletFailure::coded(
        FailureCode::NewKeysNeedShieldedRecipient,
        "New keys can only pay an address with an Ironwood receiver",
    )
}

/// Reserves notes at new addresses that pay `amount_zatoshi`, for `execute_proposal`.
pub(super) fn propose_payment(
    db_path: &str,
    network: WalletNetwork,
    account: AccountUuid,
    send_flow_id: &str,
    to_address: &str,
    amount_zatoshi: u64,
    memo: Option<&str>,
) -> Result<ProposalResult, WalletFailure> {
    let payment = Payment {
        recipient: recipient(network, to_address)?,
        address: to_address
            .parse()
            .map_err(|e| format!("Bad address: {e}"))?,
        amount: amount_zatoshi,
        memo: match memo {
            Some(memo) => Memo::from_bytes(memo.as_bytes())
                .map_err(|e| format!("Bad memo: {e}"))?
                .into(),
            None => MemoBytes::empty(),
        },
    };
    with_wallet_db_write_lock("key_switch.propose_payment", || {
        proposal_locks::require_active_session()?;
        let mut db = open_wallet_db(db_path, network)?;
        let (target_height, mut ironwood) = new_notes(&db, network, account)?;
        let count = payment_notes(&ironwood, amount_zatoshi)?;
        ironwood.truncate(count);
        let transfer = Transfer {
            ironwood,
            payment: Some(payment),
            ..Transfer::new(account, network, send_flow_id, target_height)
        };
        Ok(ProposalResult {
            proposal_id: transfer.reserve(&mut db, db_path)?,
            needs_sapling_params: false,
            fee_zatoshi: payment_fee(count),
        })
    })
}

/// How many of `notes` a payment of `amount` spends.
fn payment_notes(notes: &[Note], amount: u64) -> Result<usize, String> {
    match plan::payment(&values(notes), amount) {
        Some(count) if count <= PAYMENT_NOTES => Ok(count),
        Some(count) => {
            let (needed, most) = (count as u32, PAYMENT_NOTES as u32);
            Err(format_tx_limit_exceeded_error(
                needed,
                most,
                0,
                RELAY_LIMIT,
                false,
            ))
        }
        None => Err(INSUFFICIENT.into()),
    }
}

/// The fee of a payment of `amount_zatoshi` from the new keys.
pub(super) fn estimate_payment_fee(
    db_path: &str,
    network: WalletNetwork,
    account: AccountUuid,
    to_address: &str,
    amount_zatoshi: u64,
) -> Result<u64, WalletFailure> {
    recipient(network, to_address)?;
    let db = open_wallet_db_for_read(db_path, network)?;
    let (_, notes) = new_notes(&db, network, account)?;
    Ok(payment_fee(payment_notes(&notes, amount_zatoshi)?))
}

/// The largest payment that the new keys can make now.
pub(super) fn estimate_largest_payment(
    db_path: &str,
    network: WalletNetwork,
    account: AccountUuid,
    to_address: &str,
) -> Result<SendMaxEstimateResult, WalletFailure> {
    recipient(network, to_address)?;
    let db = open_wallet_db_for_read(db_path, network)?;
    let (_, notes) = new_notes(&db, network, account)?;
    let (amount_zatoshi, count) = plan::largest_payment(&values(&notes)).ok_or(INSUFFICIENT)?;
    Ok(SendMaxEstimateResult {
        amount_zatoshi,
        fee_zatoshi: payment_fee(count),
        needs_sapling_params: false,
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::wallet::keys;

    /// Only that account's own seed fills the gap.
    #[test]
    fn an_account_from_an_older_version_gets_its_new_keys_from_the_seed() {
        let network = WalletNetwork::Test;
        let dir = tempfile::tempdir().unwrap();
        let db_path = dir.path().join("wallet.db").display().to_string();
        let seed = SecretVec::new(vec![7; 32]);
        let birthday = Some(4_000_000);
        // The network has no NU9 yet, so this stores no new keys.
        keys::ensure_db_initialized(&db_path, network).unwrap();
        let (account, _) = keys::add_account(&db_path, network, "Old", &seed, birthday).unwrap();
        assert!(!needs_seed(&db_path, network, &account).unwrap());

        crate::wallet::network::configure_testnet_nu9_activation_height(4_795_153).unwrap();
        assert!(needs_seed(&db_path, network, &account).unwrap());
        let other = SecretVec::new(vec![9; 32]);
        assert!(store_seed_keys(&db_path, network, &account, &other).is_err());
        assert!(needs_seed(&db_path, network, &account).unwrap());
        store_seed_keys(&db_path, network, &account, &seed).unwrap();
        assert!(!needs_seed(&db_path, network, &account).unwrap());
    }
}
