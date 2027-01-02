//! An account's new keys after NU9, see `docs/key-switch.md` for the whole story.
//!
//! An account keeps its viewing key and gets a second one, whose addresses commit to a
//! Bonsai public key. A key switch moves the notes at old addresses to it, and can pay someone
//! at the same time. Payments then spend the notes at new addresses, and transparent and
//! Quantum-Safe coins can move to them. The wallet library picks the notes and coins, and builds,
//! proves and stores all of these. This module reserves the inputs like any other proposal, brings
//! the note trees up to date, and broadcasts what was made.

mod ironwood;
mod keystone;
pub(super) mod sapling;
#[cfg(feature = "bonsai-regtest")]
pub(super) mod shield;
mod transfer;
mod vault;

pub(crate) use vault::vault_new_keys_missing;
pub(super) use vault::VaultTransfer;

use orchard::keys::Scope;
use secrecy::SecretVec;
use zcash_client_backend::{
    data_api::{Account as _, WalletRead},
    pq_shielded::{
        self, hybrid_ironwood, largest_key_switch_payment, largest_payment, plan_key_switches,
        propose_max_payment, propose_payment as choose_notes, Error, OldPool, Payment, Proposal,
        Request, ReviewedTerms, Spendable, PAYMENT_RECIPIENTS,
    },
};
use zcash_client_sqlite::AccountUuid;
use zcash_keys::address::{Address, UnifiedAddress};
use zcash_protocol::{
    consensus::{BlockHeight, BranchId, NetworkUpgrade, Parameters},
    memo::MemoBytes,
    value::Zatoshis,
};

pub(crate) use keystone::{connected_keys, keys_missing, store_keys};
#[cfg(feature = "bonsai-hardware")]
pub(crate) use transfer::coins_signing_time;
pub(super) use transfer::{claim, Transfer};
pub(crate) use transfer::{
    finish, moved_by_payment, prepare_note_recovery, read_reply, set_recovery_prompt, sign_request,
    switches_keys,
};

use super::{
    open_readonly_conn, open_wallet_db, open_wallet_db_for_read,
    pool_migration::one_step::{PoolMigrationBatch, PoolMigrationBatchProposal, PLAN_CHANGED},
    proposal_locks,
    send::{payment_link_batch_not_one_transaction, CardInput},
    tx_limits::format_tx_limit_exceeded_error,
    wallet_target_height, ProposalResult, SendMaxEstimateResult, WalletDatabase,
};
use crate::wallet::{
    confirmations_policy,
    db::with_wallet_db_write_lock,
    failure::{FailureCode, WalletFailure},
    keys::{hardware_signer_kind, parse_account_uuid, HardwareSignerKind},
    network::WalletNetwork,
    sync_engine::gift_card_claim,
};
use transfer::What;

/// Dart shows its own copy for a message with "insufficient funds", also while it looks for the
/// most that a swap can take.
const INSUFFICIENT: &str = "Insufficient funds in the shielded balance for the payment and its fee";

/// Dart asks to wait for the sync at a message with "wallet must sync".
const MUST_SYNC: &str = "Wallet must sync before it spends shielded funds";

/// The most notes that one payment spends.
const PAYMENT_NOTES: u32 = 15;

/// The fee to redeem a Gift Card made from NU9 on, which holds one or two notes. The app sets
/// aside more for one that it funds from more than ten notes, since that card gets three.
pub(crate) const CARD_CLAIM_FEE: u64 = 64_000;

/// The pool that a key switch empties, if `crossing` is the app's name for one among its pool
/// migrations.
pub(crate) fn old_pool(crossing: &str) -> Option<OldPool> {
    match crossing {
        "orchard_to_new_keys" => Some(OldPool::Orchard),
        "ironwood_to_new_keys" => Some(OldPool::Ironwood),
        _ => None,
    }
}

/// The largest transaction in bytes that nodes relay from NU9.
const RELAY_LIMIT: u32 = 320_000;

/// [`RELAY_LIMIT`], if `raw` is a transaction for NU9. The branch id follows the version and
/// the version group id.
pub(super) fn relay_limit(raw: &[u8]) -> Option<u32> {
    let nu9 = u32::from(BranchId::Nu9).to_le_bytes();
    (raw.get(8..12) == Some(&nu9)).then_some(RELAY_LIMIT)
}

/// What to show for an `error` of the wallet library.
fn message<E: std::fmt::Debug>(error: Error<E>) -> String {
    match error {
        Error::NotScanned | Error::SenderHistoryPending => MUST_SYNC.into(),
        // A block was scanned while the payment history was read, so reading it again helps.
        Error::Invalid("Chain changed during replay") => MUST_SYNC.into(),
        Error::InsufficientFunds => INSUFFICIENT.into(),
        error => error.to_string(),
    }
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

/// Whether a Gift Card's wallet has to be made again to see funds at the card's new address: an
/// older version made it without the new keys, and it has made no transaction that would be lost.
pub(crate) fn card_wallet_needs_reimport(
    db_path: &str,
    network: WalletNetwork,
    account_uuid: &str,
) -> Result<bool, String> {
    if !needs_seed(db_path, network, account_uuid)? {
        return Ok(false);
    }
    open_readonly_conn(db_path)?
        .query_row(
            "SELECT NOT EXISTS(SELECT 1 FROM transactions WHERE created IS NOT NULL)",
            [],
            |row| row.get(0),
        )
        .map_err(|e| format!("Read the Gift Card's transactions: {e}"))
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
    with_wallet_db_write_lock("key_switch.store_seed_keys", || {
        open_wallet_db(db_path, network)?
            .store_switched_key_of_seed(account, seed)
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
pub(crate) fn pays_from_new_keys(db_path: &str, network: WalletNetwork) -> Result<bool, String> {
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
/// one send can't combine. A Gift Card's wallet keeps the address that its link was made with,
/// which tells the app whose wallet it is.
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
    if gift_card_claim::is_card(&open_readonly_conn(db_path)?)? {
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

/// The account's fixed PQ address of one kind. The normal address and its rotation are independent
/// of it.
///
/// With `request_discovery_tags`, the address asks senders for a tag that a wallet can look up over
/// PIR. Scanning finds payments to both kinds. They have different indexes, because anyone who saw
/// both kinds at one index could tell that they belong to one wallet. Both indexes are within what a
/// wallet restored from its seed looks for.
pub(crate) fn hybrid_receive_address(
    db_path: &str,
    network: WalletNetwork,
    account: AccountUuid,
    request_discovery_tags: bool,
) -> Result<Option<String>, String> {
    use zcash_client_backend::data_api::HybridAddressStore;
    if network.hybrid_domain().is_none() {
        return Ok(None);
    }
    with_wallet_db_write_lock("key_switch.hybrid_receive_address", || {
        let mut db = open_wallet_db(db_path, network)?;
        if target_height(&db, network)?.is_none()
            || (!has_switched(db_path, network, account)? && has_old_notes(db_path, account)?)
        {
            return Ok(None);
        }
        let Some(key) = db
            .get_switched_ironwood_keys()
            .map_err(|e| e.to_string())?
            .remove(&account)
        else {
            return Ok(None);
        };
        let index = u32::from(request_discovery_tags);
        db.retain_hybrid_addresses(account, 2)
            .map_err(|e| e.to_string())?;
        Ok(Some(
            hybrid_ironwood::ViewingKey::new(key)
                .receiver_at(index, Scope::External)
                .with_pir_discovery(request_discovery_tags)
                .encode(network.network_type()),
        ))
    })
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
        "From NU9 on this hardware wallet can't sign a move to a shielded address yet",
    )
}

/// The hardware wallet that signs for `account`, if one does.
fn signer(account: &zcash_client_sqlite::wallet::Account) -> Option<HardwareSignerKind> {
    hardware_signer_kind(account.source())
}

/// Whether the holder of the account's keys can approve a key switch.
pub(super) fn approves_key_switches<D: WalletRead<AccountId = AccountUuid>>(
    db: &D,
    network: WalletNetwork,
    owner: Option<&zcash_client_sqlite::wallet::Account>,
) -> Result<bool, D::Error> {
    let Some(owner) = owner else { return Ok(false) };
    match signer(owner) {
        None | Some(HardwareSignerKind::Keystone) => Ok(true),
        Some(HardwareSignerKind::Vault) if network == WalletNetwork::Test => {
            Ok(db.get_switched_ironwood_keys()?.contains_key(&owner.id()))
        }
        _ => Ok(false),
    }
}

/// The key switches that move the account's spendable funds in `pool` to its new keys now. None
/// before NU9, and for a hardware wallet that can't approve a key switch.
fn plan(
    db: &WalletDatabase,
    network: WalletNetwork,
    account: AccountUuid,
    pool: OldPool,
) -> Result<(Vec<ReviewedTerms>, Spendable), String> {
    let owner = db.get_account(account).map_err(|e| e.to_string())?;
    let policy = confirmations_policy();
    let Some(target) = target_height(db, network)? else {
        return Ok((vec![], policy.into()));
    };
    if !approves_key_switches(db, network, owner.as_ref()).map_err(|e| e.to_string())? {
        return Ok((vec![], policy.into()));
    }
    let mut batches = match plan_key_switches(db, &network, account, pool, policy) {
        Err(Error::NothingToMove | Error::NotesWaiting) => vec![],
        plan => plan.map_err(message)?,
    };
    let inputs = if pool == OldPool::Ironwood
        && owner.as_ref().and_then(signer) == Some(HardwareSignerKind::Vault)
    {
        vault::ordinary_switches(db, &mut batches, target - 1)?
    } else {
        policy.into()
    };
    Ok((batches, inputs))
}

/// The height of the next block, if NU9 is active there.
pub(super) fn target_height(
    db: &WalletDatabase,
    network: WalletNetwork,
) -> Result<Option<BlockHeight>, String> {
    let target = wallet_target_height(db)?.map(BlockHeight::from);
    Ok(target.filter(|&target| network.is_nu_active(NetworkUpgrade::Nu9, target)))
}

impl From<&ReviewedTerms> for PoolMigrationBatch {
    fn from(terms: &ReviewedTerms) -> Self {
        Self {
            input_zatoshi: terms.value(),
            fee_zatoshi: terms.fee(),
            note_count: terms.inputs().len() as u32,
            public_zatoshi: terms.released().map_or(0, |(_, value)| value),
            needs_note_recovery: terms.released().is_some(),
        }
    }
}

/// The key switches that move the account's spendable funds in `pool` to its new keys now, in
/// the order they are sent.
pub(crate) fn get_plan(
    db_path: &str,
    network: WalletNetwork,
    account_uuid: &str,
    pool: OldPool,
) -> Result<Vec<PoolMigrationBatch>, String> {
    let db = open_wallet_db_for_read(db_path, network)?;
    let (plan, _) = plan(&db, network, parse_account_uuid(account_uuid)?, pool)?;
    Ok(plan.iter().map(Into::into).collect())
}

/// How far an account is with the key switches of a pool.
#[derive(Debug, Default, PartialEq)]
pub(crate) struct Progress {
    /// Transactions that moved notes of the pool and are mined, payments among them.
    pub mined: u32,
    /// Whether a key switch of either pool can still be mined.
    pub confirming: bool,
}

/// The [`Progress`] with `pool`. From NU9 on every transaction that spends notes at old addresses
/// is a key switch.
pub(crate) fn progress(
    db_path: &str,
    network: WalletNetwork,
    account_uuid: &str,
    pool: OldPool,
) -> Result<Progress, String> {
    let account = parse_account_uuid(account_uuid)?;
    let target = target_height(&open_wallet_db_for_read(db_path, network)?, network)?;
    let nu9 = network.activation_height(NetworkUpgrade::Nu9);
    let Some((target, nu9)) = target.zip(nu9) else {
        return Ok(Progress::default());
    };
    open_readonly_conn(db_path)?
        .query_row(
            "WITH switches AS (
                 SELECT spent.transaction_id, note.account_id, 0 AS orchard
                 FROM ironwood_received_note_spends spent
                 JOIN ironwood_received_notes note ON note.id = spent.ironwood_received_note_id
                 WHERE note.switched_recipient IS NULL
                 UNION
                 SELECT spent.transaction_id, note.account_id, 1
                 FROM orchard_received_note_spends spent
                 JOIN orchard_received_notes note ON note.id = spent.orchard_received_note_id
             )
             SELECT COUNT(CASE WHEN switches.orchard = ?2 THEN tx.mined_height END),
                 COUNT(*) > COUNT(tx.mined_height)
             FROM switches
             JOIN accounts ON accounts.id = switches.account_id
             JOIN transactions tx ON tx.id_tx = switches.transaction_id
             WHERE accounts.uuid = ?1
                 AND (tx.mined_height >= ?3 OR (tx.mined_height IS NULL AND tx.expiry_height >= ?4))",
            rusqlite::params![
                account.expose_uuid(),
                pool == OldPool::Orchard,
                u32::from(nu9),
                u32::from(target),
            ],
            |row| {
                Ok(Progress {
                    mined: row.get(0)?,
                    confirming: row.get(1)?,
                })
            },
        )
        .map_err(|e| format!("Read the account's key switches: {e}"))
}

/// Reserves the notes of the first key switch of the current plan for `pool` for
/// `execute_proposal`. Fails with [`PLAN_CHANGED`] unless it still spends and pays what the user
/// approved, and while another key switch is confirming.
pub(crate) fn propose(
    db_path: &str,
    network: WalletNetwork,
    account_uuid: &str,
    pool: OldPool,
    send_flow_id: &str,
    approved_input_zatoshi: u64,
    approved_fee_zatoshi: u64,
) -> Result<PoolMigrationBatchProposal, String> {
    let account = parse_account_uuid(account_uuid)?;
    with_wallet_db_write_lock("key_switch.propose", || {
        proposal_locks::require_active_session()?;
        let mut db = open_wallet_db(db_path, network)?;
        let (plan, policy) = plan(&db, network, account, pool)?;
        let request = Request::KeySwitch(pool);
        let proposal = match pq_shielded::propose(&db, &network, account, request, policy) {
            Err(Error::NothingToMove | Error::NotesWaiting) => return Err(PLAN_CHANGED.into()),
            proposal => proposal.map_err(message)?,
        };
        let terms = proposal.terms();
        if plan.is_empty()
            || (terms.value(), terms.fee()) != (approved_input_zatoshi, approved_fee_zatoshi)
            || progress(db_path, network, account_uuid, pool)?.confirming
        {
            return Err(PLAN_CHANGED.into());
        }
        let batch = terms.into();
        let transfer = Transfer::new(
            account,
            network,
            send_flow_id,
            target_height(&db, network)?.ok_or(PLAN_CHANGED)?,
            What::Library(proposal),
        );
        Ok(PoolMigrationBatchProposal {
            proposal_id: transfer.reserve(&mut db, db_path)?,
            batch,
            remaining_batches: plan.len() as u32 - 1,
            needs_sapling_params: false,
        })
    })
}

/// A hybrid receiver fixes the delivery method, including for fee estimates.
/// Unknown schemes and mixed recipients must never fall back to plain ECDH.
pub(super) fn hybrid_network(
    network: WalletNetwork,
    ua: &UnifiedAddress,
) -> Result<Option<hybrid_ironwood::Network>, String> {
    if ua
        .unknown()
        .iter()
        .any(|(code, _)| *code == zcash_address::unified::hybrid::TYPECODE)
    {
        return Err("Unsupported PQ address format".into());
    }
    if ua.pq_hybrid_ironwood().is_none() {
        return Ok(None);
    }
    let domain = network
        .hybrid_domain()
        .ok_or("PQ shielded addresses require an NU9 test network")?;
    hybrid_ironwood::Address::parse(network.network_type(), &ua.encode(&network))
        .ok_or("Invalid PQ shielded address")?;
    Ok(Some(domain))
}

/// The network of a hybrid `address`, or `None` for another one that new keys can pay: one with
/// an Ironwood receiver, a transparent or a Quantum-Safe one. They can't pay the others.
fn check_recipient(
    network: WalletNetwork,
    address: &str,
    vault: bool,
) -> Result<Option<hybrid_ironwood::Network>, WalletFailure> {
    use zcash_address::unified::Typecode;
    let address = Address::decode(&network, address).ok_or("Bad address")?;
    if vault {
        let Address::Unified(ua) = &address else {
            return Err("Vault requires a shielded recipient".into());
        };
        // Vault can review standalone scanning addresses, but not PIR discovery tags.
        if network == WalletNetwork::Test
            && ua.pq_hybrid_ironwood().is_some()
            && ua.receiver_types().len() == 1
            && hybrid_ironwood::Address::parse(network.network_type(), &ua.encode(&network))
                .is_some_and(|address| !address.pir_discovery())
        {
            return Ok(hybrid_network(network, ua)?);
        }
        if !ua.has_orchard()
            || ua.receiver_types().iter().any(|receiver| {
                !matches!(
                    *receiver,
                    Typecode::ORCHARD | Typecode::SAPLING | Typecode::P2PKH | Typecode::P2SH
                )
            })
        {
            return Err("Vault cannot review the additional receivers in this address".into());
        }
    }
    match address {
        Address::Unified(ua) => {
            let hybrid = hybrid_network(network, &ua)?;
            // Funds for an address with a shielded receiver never go to its transparent one.
            let coins = ua.has_transparent() || ua.pq_transparent().is_some();
            let coins = coins && !ua.has_sapling();
            if hybrid.is_some() || ua.has_orchard() || coins {
                return Ok(hybrid);
            }
        }
        Address::Transparent(_) => return Ok(None),
        Address::Sapling(_) | Address::Tex(_) => {}
    }
    Err(WalletFailure::coded(
        FailureCode::NewKeysCantPayAddress,
        "New keys can't pay a Sapling or TEX address",
    ))
}

/// The old notes this signer can use if its new keys cannot cover a payment.
/// Vault reviews every receiver in a single shielded destination.
fn payment_inputs(
    db: &WalletDatabase,
    network: WalletNetwork,
    account: AccountUuid,
    addresses: impl IntoIterator<Item = String>,
) -> Result<Option<Spendable>, WalletFailure> {
    let owner = db
        .get_account(account)
        .map_err(|e| e.to_string())?
        .ok_or("Account not found")?;
    let vault = signer(&owner) == Some(HardwareSignerKind::Vault);
    let mut hybrid = false;
    for (i, address) in addresses.into_iter().enumerate() {
        if vault && i > 0 {
            return Err(payment_link_batch_not_one_transaction());
        }
        hybrid |= check_recipient(network, &address, vault)?.is_some();
    }
    // KeySwitch cannot deliver a hybrid output, even for a checked set of old notes.
    if vault && hybrid {
        return Ok(None);
    }
    if !approves_key_switches(db, network, Some(&owner)).map_err(|e| e.to_string())? {
        return Ok(None);
    }
    if vault {
        let (batches, inputs) = plan(db, network, account, OldPool::Ironwood)?;
        return Ok((!batches.is_empty()).then_some(inputs));
    }
    Ok(Some(confirmations_policy().into()))
}

/// A payment from an account's notes, as the user entered it.
pub(super) struct NotePayment {
    /// Whom it pays. A Keystone shows the address of each as it is written here.
    pub(super) payments: Vec<Payment>,
    /// A memo to the account itself, which comes with its change.
    pub(super) change_memo: Option<MemoBytes>,
}

impl NotePayment {
    /// Pays `amount_zatoshi` to `address`, without a memo.
    pub(super) fn to(address: &str, amount_zatoshi: u64) -> Result<Self, String> {
        let to = address.parse().map_err(|e| format!("Bad address: {e}"))?;
        let amount = Zatoshis::from_u64(amount_zatoshi).map_err(|_| "Bad amount")?;
        Ok(Self {
            payments: vec![Payment::without_memo(to, amount)],
            change_memo: None,
        })
    }
}

/// The most payments that one transaction from new keys makes.
pub(super) const MOST_PAYMENTS: usize = PAYMENT_RECIPIENTS;

/// Reserves notes that make `payment`, for `execute_proposal`.
pub(super) fn propose_payment(
    db_path: &str,
    network: WalletNetwork,
    account: AccountUuid,
    send_flow_id: &str,
    payment: NotePayment,
) -> Result<ProposalResult, WalletFailure> {
    reserve_payment(db_path, network, account, send_flow_id, false, |db| {
        plan_payment(db, network, account, payment)
    })
}

/// Reserves the notes of a Gift Card's wallet that [`claim_card`] spends, for
/// `execute_proposal`.
pub(super) fn propose_card_claim(
    db_path: &str,
    network: WalletNetwork,
    account: AccountUuid,
    send_flow_id: &str,
    payment: NotePayment,
) -> Result<ProposalResult, WalletFailure> {
    reserve_payment(db_path, network, account, send_flow_id, true, |db| {
        let card = card_notes(db, db_path, account)?;
        claim_card(db, network, account, &card, payment)
    })
}

/// Reserves the notes of the payment that `propose` makes. `is_card` says that the wallet is a
/// Gift Card's.
fn reserve_payment(
    db_path: &str,
    network: WalletNetwork,
    account: AccountUuid,
    send_flow_id: &str,
    is_card: bool,
    propose: impl FnOnce(&WalletDatabase) -> Result<Proposal<AccountUuid>, WalletFailure>,
) -> Result<ProposalResult, WalletFailure> {
    with_wallet_db_write_lock("key_switch.propose_payment", || {
        proposal_locks::require_active_session()?;
        let mut db = open_wallet_db(db_path, network)?;
        let proposal = propose(&db)?;
        let fee_zatoshi = proposal.terms().fee();
        let mut transfer = Transfer::new(
            account,
            network,
            send_flow_id,
            target_height(&db, network)?.ok_or("The network is not at NU9")?,
            What::Library(proposal),
        );
        transfer.is_card = is_card;
        Ok(ProposalResult {
            proposal_id: transfer.reserve(&mut db, db_path)?,
            needs_sapling_params: false,
            fee_zatoshi,
        })
    })
}

/// The payment of `payments`. The new keys make it if they can, and otherwise a key switch that
/// moves the change to them, which can only pay one shielded address.
fn plan_payment(
    db: &WalletDatabase,
    network: WalletNetwork,
    account: AccountUuid,
    NotePayment {
        mut payments,
        change_memo,
    }: NotePayment,
) -> Result<Proposal<AccountUuid>, WalletFailure> {
    let inputs = payment_inputs(
        db,
        network,
        account,
        payments.iter().map(|p| p.recipient_address().to_string()),
    )?;
    let (policy, several) = (confirmations_policy(), payments.len() > 1);
    let proposal = if !several {
        // A key switch has no change to put a memo on.
        let inputs = inputs.filter(|_| change_memo.is_none());
        let payment = payments.remove(0);
        if let Some(checked @ Spendable::Checked { .. }) = inputs {
            // Prefer switched funds as usual, but never let the library pick a
            // recovered bundle when the payment needs a key switch.
            match choose_notes(db, &network, account, payment.clone(), false, policy) {
                Err(Error::InsufficientFunds | Error::TooManyNotes) => pq_shielded::propose(
                    db,
                    &network,
                    account,
                    Request::KeySwitchPayment(payment),
                    checked,
                ),
                other => other,
            }
        } else {
            choose_notes(db, &network, account, payment, inputs.is_some(), policy)
        }
    } else {
        let request = Request::IronwoodPayment(payments);
        pq_shielded::propose(db, &network, account, request, policy)
    };
    match proposal {
        Ok(proposal) => Ok(match change_memo {
            Some(memo) => proposal.with_change_memo(memo),
            None => proposal,
        }),
        Err(Error::TooManyNotes) if several => Err(payment_link_batch_not_one_transaction()),
        Err(Error::TooManyNotes) => Err(format_tx_limit_exceeded_error(
            PAYMENT_NOTES + 1,
            PAYMENT_NOTES,
            0,
            RELAY_LIMIT,
            false,
        )
        .into()),
        Err(error) => Err(message(error).into()),
    }
}

/// The unspent notes of the Gift Card whose wallet this is, once its check has confirmed them.
fn card_notes(
    db: &WalletDatabase,
    db_path: &str,
    account: AccountUuid,
) -> Result<CardInput, WalletFailure> {
    let card = CardInput::load(db, db_path, account)?;
    Ok(card.ok_or("Insufficient balance: Gift Card check pending")?)
}

/// The payment from a Gift Card's notes. It switches keys if they sit at an old address, as those
/// of a card from before NU9 do. Whoever has the card's link has its keys, so they don't read who
/// was paid.
fn claim_card(
    db: &WalletDatabase,
    network: WalletNetwork,
    account: AccountUuid,
    card: &CardInput,
    NotePayment { mut payments, .. }: NotePayment,
) -> Result<Proposal<AccountUuid>, WalletFailure> {
    let payment = payments.remove(0);
    check_recipient(network, &payment.recipient_address().to_string(), false)?;
    let request = if card.has_new_notes() {
        Request::IronwoodPayment(vec![payment])
    } else {
        Request::KeySwitchPayment(payment)
    };
    let proposal = pq_shielded::propose(db, &network, account, request, card.spendable());
    Ok(proposal.map_err(message)?.unreadable_by_sender())
}

/// The most that a Gift Card can pay `to_address`, which leaves nothing on it.
pub(super) fn estimate_card_claim(
    db_path: &str,
    network: WalletNetwork,
    account: AccountUuid,
    to_address: &str,
) -> Result<SendMaxEstimateResult, WalletFailure> {
    let db = open_wallet_db_for_read(db_path, network)?;
    let card = card_notes(&db, db_path, account)?;
    let largest = if card.has_new_notes() {
        largest_payment(&db, &network, account, card.spendable())
    } else {
        largest_key_switch_payment(&db, &network, account, card.spendable())
    };
    let largest = largest.map_err(message)?;
    let amount = largest.ok_or("Insufficient balance for Gift Card claim")?;
    let amount = amount.into_u64();
    let payment = NotePayment::to(to_address, amount)?;
    let proposal = claim_card(&db, network, account, &card, payment)?;
    Ok(SendMaxEstimateResult {
        amount_zatoshi: amount,
        fee_zatoshi: proposal.terms().fee(),
        needs_sapling_params: false,
    })
}

/// The fee of `payment`.
pub(super) fn estimate_payment_fee(
    db_path: &str,
    network: WalletNetwork,
    account: AccountUuid,
    payment: NotePayment,
) -> Result<u64, WalletFailure> {
    let db = open_wallet_db_for_read(db_path, network)?;
    Ok(plan_payment(&db, network, account, payment)?.terms().fee())
}

/// What a payment of `amount_zatoshi` would move to the account's new keys, or `None` if it
/// wouldn't switch them.
pub(crate) fn estimate_moved_by_payment(
    db_path: &str,
    network: WalletNetwork,
    account_uuid: &str,
    to_address: &str,
    amount_zatoshi: u64,
) -> Result<Option<u64>, WalletFailure> {
    if !pays_from_new_keys(db_path, network)? {
        return Ok(None);
    }
    let account = parse_account_uuid(account_uuid)?;
    let db = open_wallet_db_for_read(db_path, network)?;
    let payment = NotePayment::to(to_address, amount_zatoshi)?;
    let proposal = plan_payment(&db, network, account, payment)?;
    Ok(proposal.terms().key_switch_change())
}

/// The largest payment to `to_address` that the account can make now.
pub(super) fn estimate_largest_payment(
    db_path: &str,
    network: WalletNetwork,
    account: AccountUuid,
    to_address: &str,
) -> Result<SendMaxEstimateResult, WalletFailure> {
    let db = open_wallet_db_for_read(db_path, network)?;
    let inputs = payment_inputs(&db, network, account, [to_address.to_owned()])?;
    let to = to_address
        .parse()
        .map_err(|e| format!("Bad address: {e}"))?;
    let policy = confirmations_policy();
    let most = if let Some(checked @ Spendable::Checked { .. }) = inputs {
        let new = pq_shielded::largest_payment(&db, &network, account, policy).map_err(message)?;
        let old =
            largest_key_switch_payment(&db, &network, account, checked.clone()).map_err(message)?;
        if let Some(amount) = old.filter(|&amount| Some(amount) > new) {
            let request = Request::KeySwitchPayment(Payment::without_memo(to, amount));
            pq_shielded::propose(&db, &network, account, request, checked)
        } else {
            propose_max_payment(&db, &network, account, to, None, false, policy)
        }
    } else {
        propose_max_payment(&db, &network, account, to, None, inputs.is_some(), policy)
    };
    let most = most.map_err(message)?;
    let terms = most.terms();
    let paid = match terms.request() {
        Request::IronwoodPayment(payments) => payments.first().and_then(Payment::amount),
        Request::KeySwitchPayment(payment) => payment.amount(),
        _ => None,
    };
    Ok(SendMaxEstimateResult {
        amount_zatoshi: paid.ok_or(INSUFFICIENT)?.into_u64(),
        fee_zatoshi: terms.fee(),
        needs_sapling_params: false,
    })
}

#[cfg(test)]
mod tests;
#[cfg(test)]
pub(in crate::wallet) use tests::vault_rounds::{activate_testnet, funded_from_qr, HEIGHT};
#[cfg(test)]
pub(in crate::wallet) use tests::Fixture;
