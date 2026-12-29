//! Bonsai payments on the configured network. The ordinary Send API dispatches
//! here for PQ receivers.
//! Quotes have no durable effects; reviewed requests reserve both consensus input namespaces.
use super::*;
use crate::wallet::{
    db::{open_wallet_raw_conn_with_timeout, READ_DB_BUSY_TIMEOUT},
    failure::{FailureCode, SignerLimit, WalletFailure},
    keys,
    network::{bonsai_activation, bonsai_network},
    signer_capability::{self, SignerCapability},
};
use ::pczt::v3::Pczt;
use rusqlite::{params, OptionalExtension};
use secrecy::{ExposeSecret, SecretVec};
use std::{collections::HashMap, sync::LazyLock};
use transparent::{
    address::TransparentAddress,
    bundle::OutPoint,
    keys::{NonHardenedChildIndex, TransparentKeyScope},
};
use uuid::Uuid;
use zakura_pq_keys::{PqKeyIndex, PqKeyPolicy, PqSignRequest, PqSigner, SeedPqSigner};
use zcash_client_backend::{
    data_api::{
        read_history_transaction,
        wallet::input_selection::{LockFilter, LockedInputPolicy},
        Account, CoinbaseFilter, InputSource, WalletRead,
    },
    pq_transparent::{
        payment::{self, Change, Destination, PaymentAmount, QuotedPayment, SelectedCoin},
        PqTransparentReceiver as BonsaiReceiver,
    },
    wallet::{OutputRef, TransparentAddressMetadata, WalletTransparentOutput},
};
use zcash_client_sqlite::wallet::pq_transparent::{
    IssuedReceiver, PqTransparentSync as BonsaiSync,
};
use zcash_keys::keys::UnifiedSpendingKey;
use zcash_primitives::transaction::{fees::zip317::FeeRule, Transaction, TransactionBranch};
use zcash_protocol::{
    consensus::{BlockHeight, BranchId, NetworkConstants, NetworkUpgrade, Parameters},
    value::Zatoshis,
    PoolType,
};

use super::key_switch::shield::{self, Sources};

pub(crate) mod conversion;
pub(crate) mod history;
pub(crate) mod holdings;
#[cfg(feature = "bonsai-hardware")]
pub(crate) mod keystone;
#[cfg(feature = "bonsai-hardware")]
pub(crate) mod ledger;
mod legacy_recovery;
pub(crate) mod shielded;
mod signing_checks;
mod tex;
pub(crate) mod vault;

fn error(e: impl std::fmt::Display) -> String {
    e.to_string()
}

/// Read both stores in one snapshot so moving a device key into the SDK cannot
/// look like an empty account. Even spent or unscanned keys require discovery.
pub(crate) fn has_receive_key(path: &str, id: AccountUuid) -> Result<bool, String> {
    let mut conn = open_readonly_conn(path)?;
    let tx = conn.transaction().map_err(error)?;
    let uuid = id.expose_uuid();
    let source: Option<String> = tx
        .query_row(
            "SELECT key_source FROM accounts WHERE uuid=?1",
            [uuid],
            |r| r.get(0),
        )
        .optional()
        .map_err(error)?
        .flatten();
    // Vault supports public key imports even without Ledger and Keystone support.
    let table = match keys::HardwareSignerKind::from_key_source(source.as_deref()) {
        #[cfg(feature = "bonsai-hardware")]
        Some(keys::HardwareSignerKind::Ledger) => return ledger::has_imported_receive_key(&tx, id),
        #[cfg(feature = "bonsai-hardware")]
        Some(keys::HardwareSignerKind::Keystone) => "ext_vizor_bonsai_device_keys",
        Some(keys::HardwareSignerKind::Vault) => "ext_vizor_bonsai_vault_keys",
        _ => return Ok(false),
    };
    let provisioned: bool = tx
        .query_row(
            "SELECT EXISTS(SELECT 1 FROM pq_transparent_keys k JOIN accounts a ON a.id=k.account_id
         WHERE a.uuid=?1 AND k.scope=0)",
            [uuid],
            |r| r.get(0),
        )
        .map_err(error)?;
    if provisioned || !tx.table_exists(None, table).map_err(error)? {
        return Ok(provisioned);
    }
    tx.query_row(
        &format!("SELECT EXISTS(SELECT 1 FROM {table} WHERE account_uuid=?1)"),
        [uuid],
        |r| r.get(0),
    )
    .map_err(error)
}

/// Sync can also start from the key saved at import, before the SDK has a chain tip.
pub(crate) fn has_pq_keys(
    conn: &rusqlite::Connection,
    account: AccountUuid,
) -> rusqlite::Result<bool> {
    let provisioned: bool = conn.query_row(
        "SELECT EXISTS(SELECT 1 FROM pq_transparent_keys k JOIN accounts a ON a.id=k.account_id WHERE a.uuid=?1 AND k.scope=0 AND k.key_index=0)",
        [account.expose_uuid()],
        |r| r.get(0),
    )?;
    if !provisioned && keys::has_waiting_vault_key(conn, account)? {
        return Ok(true);
    }
    #[cfg(feature = "bonsai-hardware")]
    if !provisioned && conn.table_exists(None, "ext_vizor_ledger_bonsai_keys")? {
        return conn.query_row(
            "SELECT EXISTS(SELECT 1 FROM ext_vizor_ledger_bonsai_keys
             WHERE account_uuid=?1 AND key_index=0)",
            [account.expose_uuid()],
            |r| r.get(0),
        );
    }
    Ok(provisioned)
}

/// Account `?1`'s signed payments that can still be mined after block `?2`, were
/// last tried over 20 s ago, and that nothing has seen mined. The ordinary wallet
/// sees those with Ironwood inputs. Discovery sees a payment that funds or spends
/// one of the wallet's PQ coins, since spending one need not create another. Its
/// view counts only while the key that recorded it keeps its checkpoint, because a
/// rewind clears checkpoints but keeps what the keys found until they're read again.
/// [`rebroadcast_pending`] retries these.
const AWAITING_REBROADCAST: &str = "FROM ext_vizor_bonsai_payments m
     JOIN pq_transparent_proposals p ON p.id=m.proposal_id
     WHERE m.account_uuid=?1 AND p.signed_tx IS NOT NULL AND (p.expiry_height=0 OR p.expiry_height>?2) AND m.last_attempt<unixepoch()-20
       AND NOT EXISTS(SELECT 1 FROM transactions t WHERE lower(hex(t.txid))=m.txid AND t.mined_height IS NOT NULL)
       AND NOT EXISTS(SELECT 1 FROM pq_transparent_receipts r
           JOIN pq_transparent_keys k ON k.account_id=r.account_id AND k.scope=r.scope AND k.scope=0 AND k.key_index=r.key_index
           WHERE k.scanned_height IS NOT NULL AND m.txid IN (lower(hex(r.txid)),lower(hex(r.spent_by))))";

/// Whether `account` has a payment [`rebroadcast_pending`] would retry at `tip`.
pub(crate) fn awaiting_rebroadcast(
    conn: &rusqlite::Connection,
    account: AccountUuid,
    tip: BlockHeight,
) -> rusqlite::Result<bool> {
    // Keys can be provisioned before the first discovery creates the payments table.
    let has_payments: bool = conn.query_row(
        "SELECT EXISTS(SELECT 1 FROM sqlite_master WHERE type='table' AND name='ext_vizor_bonsai_payments')",
        [],
        |r| r.get(0),
    )?;
    if !has_payments {
        return Ok(false);
    }
    conn.query_row(
        &format!("SELECT EXISTS(SELECT 1 {AWAITING_REBROADCAST})"),
        params![account.expose_uuid(), u32::from(tip)],
        |r| r.get(0),
    )
}

fn indexed_value(path: &str, id: AccountUuid) -> Result<u64, String> {
    let conn = open_readonly_conn(path)?;
    conn.query_row("SELECT COALESCE(SUM(r.value_zat),0) FROM pq_transparent_receipts r JOIN accounts a ON a.id=r.account_id WHERE a.uuid=?1 AND r.spent_by IS NULL",
        [id.expose_uuid()],|r|r.get(0)).map_err(error)
}

#[cfg(test)]
fn balance(path: &str, uuid: &str) -> Result<Option<(u64, u64)>, String> {
    balance_with_pending(
        path,
        uuid,
        &mut transactions::PendingSpendableRead::default(),
    )
}

pub(crate) fn balance_with_pending(
    path: &str,
    uuid: &str,
    pending: &mut transactions::PendingSpendableRead,
) -> Result<Option<(u64, u64)>, String> {
    use zcash_client_sqlite::wallet::pq_transparent::PqTransparentBalanceStatus;
    let id = keys::parse_account_uuid(uuid)?;
    let mut db = crate::wallet::db::open_wallet_db_readonly_with_timeout(
        path,
        bonsai_network(),
        READ_DB_BUSY_TIMEOUT,
    )?;
    let Some(tip) = db.chain_height().map_err(error)? else {
        return Ok(None);
    };
    let height = tip + 1;
    if require_index(path, id, height).is_err() {
        return Ok(None);
    }
    let policy = crate::wallet::confirmations_policy();
    let PqTransparentBalanceStatus::Complete(confirmed) =
        db.pq_transparent_balance(id, policy).map_err(error)?
    else {
        return Ok(None);
    };
    if confirmed.tip.height != u64::from(u32::from(tip))
        || (pending.tip_height != 0 && confirmed.tip.height != u64::from(pending.tip_height))
    {
        return Ok(None);
    }
    // Only attach hints to the matching balance snapshot. Never let a
    // missing hint invalidate an otherwise usable balance.
    let expected = confirmed.value_pending_spendability.into_u64();
    if expected > 0 && confirmed.tip.height == u64::from(pending.tip_height) {
        if let Ok(exposure) = db.pending_untrusted_exposure(
            id,
            zcash_client_backend::data_api::wallet::TargetHeight::from(height),
            policy,
        ) {
            if let Ok(entries) = waiting_receipts(
                path,
                id,
                pending.tip_height,
                &confirmed.tip.hash,
                expected,
                &exposure,
            ) {
                pending.entries.extend(entries);
            }
        }
    }
    Ok(Some((
        confirmed.total().into_u64(),
        confirmed.spendable_value.into_u64(),
    )))
}

/// Only recently mined receipts can be waiting on depth. The SDK validates
/// their funding and supplies the exact pending bucket, excluding reservations.
/// Fail closed on a changed tip, mismatched total or any immature coinbase.
fn waiting_receipts(
    path: &str,
    account: AccountUuid,
    tip: u32,
    hash: &[u8],
    expected: u64,
    exposure: &zcash_client_backend::data_api::wallet::PendingUntrustedExposure,
) -> Result<Vec<transactions::PendingSpendable>, String> {
    let policy = crate::wallet::confirmations_policy();
    let max_depth = u32::from(policy.untrusted());
    let conn = open_readonly_conn(path)?;
    let mut stmt = conn
        .prepare(
            "SELECT r.txid, t.mined_height, t.raw, SUM(r.value_zat),
                EXISTS (SELECT 1 FROM pq_transparent_receipts input
                        WHERE input.account_id=r.account_id AND input.spent_by=r.txid)
         FROM pq_transparent_receipts r
         JOIN accounts a ON a.id=r.account_id
         JOIN pq_transparent_transactions t ON t.txid=r.txid
         WHERE a.uuid=?1 AND r.spent_by IS NULL AND r.scope=0
           AND t.mined_height BETWEEN ?2 AND ?3
           AND EXISTS (SELECT 1 FROM blocks WHERE height=?3 AND hash=?4)
           AND NOT EXISTS (SELECT 1 FROM transparent_outpoint_reservations x
                           WHERE x.txid=r.txid AND x.output_index=r.output_index)
         GROUP BY r.txid",
        )
        .map_err(error)?;
    let mut rows = stmt
        .query(params![
            account.expose_uuid(),
            (i64::from(tip) + 2) - i64::from(max_depth),
            tip,
            hash
        ])
        .map_err(error)?;
    let mut entries = Vec::new();
    let mut total = 0u64;
    while let Some(row) = rows.next().map_err(error)? {
        let txid: Vec<u8> = row.get(0).map_err(error)?;
        let raw: Vec<u8> = row.get(2).map_err(error)?;
        let tx = read_history_transaction(&raw, BranchId::Nu8).map_err(error)?;
        if tx.is_coinbase() || tx.txid().as_ref().as_slice() != txid {
            return Ok(Vec::new());
        }
        let mined_height: u32 = row.get(1).map_err(error)?;
        let confirmations = tip - mined_height + 1;
        let value = row.get(3).map_err(error)?;
        let output_value = Zatoshis::from_u64(value)
            .unwrap_or(Zatoshis::const_from_u64(zcash_protocol::value::MAX_MONEY));
        let blocks_until_spendable = transactions::projected_confirmation_wait(
            tip.saturating_add(1),
            Some(BlockHeight::from_u32(mined_height)),
            exposure,
            output_value,
            |amount| u32::from(policy.untrusted_for_value(amount)).saturating_sub(confirmations),
        );
        if blocks_until_spendable == 0 {
            continue;
        }
        total = total.checked_add(value).ok_or("PQ receipt overflow")?;
        entries.push(transactions::PendingSpendable {
            pool: "quantum_safe",
            txid,
            value,
            is_change: row.get(4).map_err(error)?,
            confirmations,
            blocks_until_spendable,
        });
    }
    Ok(if total == expected {
        entries
    } else {
        Vec::new()
    })
}

// Use the SDK's verified coin reader and shared reservation namespace.
fn spendable_coins(
    path: &str,
    id: AccountUuid,
    height: BlockHeight,
) -> Result<Vec<zcash_client_sqlite::wallet::pq_transparent::SpendablePqTransparentCoin>, String> {
    let db = crate::wallet::db::open_wallet_db_readonly_with_timeout(
        path,
        bonsai_network(),
        READ_DB_BUSY_TIMEOUT,
    )?;
    db.spendable_pq_transparent_coins(id, height, crate::wallet::confirmations_policy())
        .map_err(error)
}

fn key_origin(
    db: &WalletDatabase,
    id: AccountUuid,
    key: &zakura_pq_keys::PqPublicKeyRecord,
) -> Result<zcash_primitives::transaction::pq::pczt::KeyOrigin, String> {
    let a = db
        .get_account(id)
        .map_err(error)?
        .ok_or("Account not found")?;
    let d = a.source().key_derivation().ok_or("Missing derivation")?;
    Ok(pq_key_origin(d.seed_fingerprint(), d.account_index(), key))
}

/// The PCZT origin of `key`, a key of ZIP 32 account `account` of the seed with
/// fingerprint `seed_fingerprint`. A payment labels each spent key with it, and its change
/// with the origin of the spent key the change pays.
fn pq_key_origin(
    seed_fingerprint: &zip32::fingerprint::SeedFingerprint,
    account: zip32::AccountId,
    key: &zakura_pq_keys::PqPublicKeyRecord,
) -> zcash_primitives::transaction::pq::pczt::KeyOrigin {
    zcash_primitives::transaction::pq::pczt::KeyOrigin::new(
        seed_fingerprint.to_bytes(),
        333,
        vec![
            bonsai_network().coin_type(),
            u32::from(account),
            u32::from(key.origin.scope.code()),
            key.origin.index.index(),
        ],
        key.origin.policy.scheme.code(),
        key.origin.policy.profile.code(),
    )
}

/// Extract the account and key index only for the external ZIP 333 keys Vizor uses.
/// Another ZIP can assign different meanings to the same path positions.
pub(crate) fn external_pq_key(
    origin: &zcash_primitives::transaction::pq::pczt::KeyOrigin,
) -> Option<(u32, u32)> {
    let [coin, account, 0, index] = origin.path() else {
        return None;
    };
    let policy = PqKeyPolicy::first_slice();
    (origin.zip_number() == 333
        && *coin == bonsai_network().coin_type()
        && *account < 1 << 31
        && PqKeyIndex::new(*index).is_some()
        && origin.scheme() == policy.scheme.code()
        && origin.mode() == policy.profile.code())
    .then_some((*account, *index))
}

#[derive(Clone, Copy, PartialEq, Eq)]
enum RequestState {
    Ready,
    VaultSigning,
    Executing,
    DiscardOnly,
}

#[derive(Clone, Copy)]
enum LegacyChange {
    Internal(NonHardenedChildIndex, Zatoshis),
    #[cfg(feature = "bonsai-hardware")]
    KeystoneInput(Zatoshis),
}

#[derive(Clone)]
struct Request {
    vault: Option<vault::round::BoundRound>,
    state: RequestState,
    network: WalletNetwork,
    path: String,
    account: AccountUuid,
    flow: String,
    durable_id: Uuid,
    envelope: Vec<u8>,
    funding: Vec<Transaction>,
    legacy: Vec<(TransparentKeyScope, NonHardenedChildIndex)>,
    pq_keys: Vec<zakura_pq_keys::PqPublicKeyRecord>,
    change_index: Option<u32>,
    legacy_change: Option<LegacyChange>,
    #[cfg(feature = "bonsai-hardware")]
    shielding: Option<ledger::Shielding>,
    tex: Option<tex::Leg>,
}
static PROCESS: LazyLock<String> = LazyLock::new(|| Uuid::new_v4().to_string());
static REQUESTS: LazyLock<Mutex<HashMap<u64, Request>>> =
    LazyLock::new(|| Mutex::new(HashMap::new()));

/// A durable staging row precedes payment reservation. Every fallible creation step is either
/// unwound here or found by recovery after process death; no caller receives a half draft.
struct DraftReservation<'a> {
    path: &'a str,
    stage: Uuid,
    durable: Option<Uuid>,
    handle: Option<u64>,
    committed: bool,
}

impl Drop for DraftReservation<'_> {
    fn drop(&mut self) {
        if self.committed {
            return;
        }
        let cleanup = || -> Result<(), String> {
            let mut db = open_wallet_db_for_read(self.path, bonsai_network())?;
            if let Some(id) = self.durable {
                db.cancel_pq_transparent_payment(id).map_err(error)?;
            }
            if let Some(handle) = self.handle {
                let lock = PROPOSAL_STORE.lock().map_err(error)?.locks.remove(&handle);
                if let Some(lock) = lock {
                    use zcash_client_backend::data_api::OutputLockStore;
                    for input in &lock.inputs {
                        db.unlock_output(input, lock.owner).map_err(error)?;
                    }
                    proposal_locks::release_with_timeout(
                        self.path,
                        lock.owner,
                        READ_DB_BUSY_TIMEOUT,
                    )?;
                }
                REQUESTS.lock().map_err(error)?.remove(&handle);
            }
            let conn = open_wallet_raw_conn_with_timeout(self.path, READ_DB_BUSY_TIMEOUT)?;
            for id in [Some(self.stage), self.durable].into_iter().flatten() {
                tex::release(&conn, id)?;
            }
            conn.execute(
                "DELETE FROM ext_vizor_bonsai_payments WHERE proposal_id=?1 OR proposal_id=?2",
                params![self.stage, self.durable],
            )
            .map_err(error)?;
            Ok(())
        };
        if let Err(e) = cleanup() {
            log::warn!("Quantum-Safe draft cleanup deferred to recovery: {e}");
        }
    }
}

fn schema(path: &str) -> Result<(), String> {
    let conn = open_wallet_raw_conn_with_timeout(path, READ_DB_BUSY_TIMEOUT)?;
    conn.execute_batch("CREATE TABLE IF NOT EXISTS ext_vizor_bonsai_payments (
        proposal_id BLOB PRIMARY KEY,
        account_uuid BLOB NOT NULL REFERENCES accounts(uuid) ON DELETE CASCADE,
        address TEXT NOT NULL, value INTEGER NOT NULL, fee INTEGER NOT NULL,
        txid TEXT, created INTEGER NOT NULL DEFAULT (unixepoch()), submitted INTEGER NOT NULL DEFAULT 0,
        owner_process TEXT NOT NULL, last_attempt INTEGER NOT NULL DEFAULT 0,
        source_pool TEXT NOT NULL, recipient_owned INTEGER NOT NULL, expiry_height INTEGER NOT NULL
    );").map_err(error)?;
    #[cfg(feature = "bonsai-hardware")]
    keystone::create_device_keys(&conn)?;
    let columns = conn
        .prepare("PRAGMA table_info(ext_vizor_bonsai_payments)")
        .map_err(error)?
        .query_map([], |r| r.get::<_, String>(1))
        .map_err(error)?
        .collect::<Result<Vec<_>, _>>()
        .map_err(error)?;
    // A TEX payment's ephemeral address and its signed leg B; see `tex`.
    for (name, kind) in [
        ("ephemeral", "TEXT"),
        ("payment_tx", "BLOB"),
        ("payment_txid", "TEXT"),
    ] {
        if !columns.iter().any(|n| n == name) {
            conn.execute(
                &format!("ALTER TABLE ext_vizor_bonsai_payments ADD COLUMN {name} {kind}"),
                [],
            )
            .map_err(error)?;
        }
    }
    if !columns.iter().any(|n| n == "recipient_pool") {
        conn.execute("ALTER TABLE ext_vizor_bonsai_payments ADD COLUMN recipient_pool TEXT NOT NULL DEFAULT 'quantum_safe'",[]).map_err(error)?;
        let rows = conn
            .prepare("SELECT proposal_id,address FROM ext_vizor_bonsai_payments")
            .map_err(error)?
            .query_map([], |r| Ok((r.get::<_, Uuid>(0)?, r.get::<_, String>(1)?)))
            .map_err(error)?
            .collect::<Result<Vec<_>, _>>()
            .map_err(error)?;
        for (id, address) in rows {
            if !is_receiver(&address, bonsai_network()) {
                conn.execute("UPDATE ext_vizor_bonsai_payments SET recipient_pool='transparent' WHERE proposal_id=?1",[id]).map_err(error)?;
            }
        }
    }
    Ok(())
}

/// Discovery supports software and Vault accounts, plus Keystone and Ledger
/// when the hardware feature is enabled.
pub(crate) fn supports(kind: Option<keys::HardwareSignerKind>) -> bool {
    match kind {
        None => true,
        Some(keys::HardwareSignerKind::Vault) => true,
        Some(keys::HardwareSignerKind::Unavailable) => false,
        Some(_) => cfg!(feature = "bonsai-hardware"),
    }
}

/// Generic payment paths exclude Vault accounts. They require a verified
/// account export and a Vault-specific request.
fn account(db: &WalletDatabase, id: AccountUuid) -> Result<zip32::AccountId, String> {
    let account = db
        .get_account(id)
        .map_err(error)?
        .ok_or("Account not found")?;
    let kind = keys::hardware_signer_kind(account.source());
    if kind == Some(keys::HardwareSignerKind::Vault) || !supports(kind) {
        return Err("Quantum-Safe payments are not supported for hardware accounts".into());
    }
    account
        .source()
        .key_derivation()
        .map(|d| d.account_index())
        .ok_or("Account has no software signer".into())
}

/// Only software accounts can authorize a payment from a local seed.
fn software_account(db: &WalletDatabase, id: AccountUuid) -> Result<zip32::AccountId, String> {
    let index = account(db, id)?;
    let account = db
        .get_account(id)
        .map_err(error)?
        .ok_or("Account not found")?;
    if keys::hardware_signer_kind(account.source()).is_some() {
        return Err("Quantum-Safe payments are not supported for hardware accounts".into());
    }
    Ok(index)
}

pub(super) fn target(db: &WalletDatabase) -> Result<BlockHeight, String> {
    let height = db
        .chain_height()
        .map_err(error)?
        .ok_or("Wallet must sync before a Quantum-Safe payment")?;
    let height = height + 1;
    if bonsai_activation(bonsai_network()).is_none_or(|activation| height < activation) {
        return Err("Quantum-Safe payments are not active at this height".into());
    }
    send::ensure_send_outside_upgrade_edge(&bonsai_network(), height)?;
    Ok(height)
}

/// Receiver classification is independent from activation, so unsupported builds can explain it.
pub(crate) fn is_receiver(encoded: &str, network: WalletNetwork) -> bool {
    use zcash_keys::address::Address;
    matches!(Address::decode(&network, encoded), Some(Address::Unified(ref a))
        if !a.has_orchard() && !a.has_sapling() && a.has_pq_transparent())
}

pub(crate) fn should_route(
    path: &str,
    network: WalletNetwork,
    uuid: &str,
    to: &str,
) -> Result<bool, String> {
    if is_receiver(to, network) {
        if bonsai_activation(network).is_none() {
            return Err("Quantum-Safe payments are not activated on this network".into());
        }
        return Ok(true);
    }
    if bonsai_activation(network).is_none() {
        return Ok(false);
    }
    let id = keys::parse_account_uuid(uuid)?;
    // Existing destinations retain their ordinary funding policy while shielded funds exist.
    // A PQ-only wallet can also pay a legacy transparent recipient.
    let legacy_destination = matches!(
        zcash_keys::address::Address::decode(&network, to),
        Some(zcash_keys::address::Address::Transparent(_))
    );
    if !legacy_destination || indexed_value(path, id)? == 0 {
        return Ok(false);
    }
    let b = transactions::get_wallet_balance(path, network, uuid)?;
    Ok(b.orchard + b.ironwood == 0)
}

/// Runs Quantum-Safe discovery for account `uuid` over `client`, connected to
/// `url`, then retries its pending payments. Returns false when discovery needs
/// new keys that only `seed` can provision. Only discovery can fail it: see
/// [`rebroadcast_account`].
pub(crate) async fn refresh(
    path: &str,
    client: &mut zcash_client_backend::proto::service::compact_tx_streamer_client::CompactTxStreamerClient<tonic::transport::Channel>,
    url: &str,
    uuid: &str,
    seed: Option<SecretVec<u8>>,
) -> Result<bool, String> {
    let complete =
        within_refresh_limit(refresh_inner(path, client, uuid, seed.map(KeySource::Seed)))
            .await?
            .is_none();
    if complete {
        rebroadcast_account(path, client, url, uuid).await;
    }
    Ok(complete)
}

/// [`refresh`] over a new channel to `url`. Opening the channel counts toward the same
/// time limit as discovery.
pub(crate) async fn refresh_at(
    path: &str,
    url: &str,
    uuid: &str,
    seed: Option<SecretVec<u8>>,
) -> Result<bool, String> {
    Ok(discover(path, url, uuid, seed).await?.is_none())
}

/// Runs discovery over a new channel to `url`, provisioning keys from `seed` when it is
/// given. Without a seed, returns the key range discovery stopped at, for another signer
/// to provide, once stored hardware keys run out.
/// Completed discovery retries pending payments, as in [`refresh`].
async fn discover(
    path: &str,
    url: &str,
    uuid: &str,
    seed: Option<SecretVec<u8>>,
) -> Result<Option<std::ops::Range<PqKeyIndex>>, String> {
    let (mut client, stopped_at) = within_refresh_limit(async {
        let mut client = crate::wallet::sync_engine::open_lwd_channel(url)
            .await
            .map_err(error)?;
        let stopped_at = refresh_inner(path, &mut client, uuid, seed.map(KeySource::Seed)).await?;
        Ok((client, stopped_at))
    })
    .await?;
    if stopped_at.is_none() {
        rebroadcast_account(path, &mut client, url, uuid).await;
    }
    Ok(stopped_at)
}

/// Fails `work` once it has run for a minute, so a stalled server can't hold the
/// sync or a payment's preparation.
async fn within_refresh_limit<T>(
    work: impl std::future::Future<Output = Result<T, String>>,
) -> Result<T, String> {
    tokio::time::timeout(std::time::Duration::from_secs(60), work)
        .await
        .map_err(|_| "Quantum-Safe discovery timed out; retry after sync".to_string())?
}

/// Retries `uuid`'s payments awaiting rebroadcast, under its own time limit. Like
/// legacy resubmission this is best effort: a failure is logged and the next
/// refresh tries again, so it never fails the refresh or the sync.
async fn rebroadcast_account(
    path: &str,
    client: &mut zcash_client_backend::proto::service::compact_tx_streamer_client::CompactTxStreamerClient<tonic::transport::Channel>,
    url: &str,
    uuid: &str,
) {
    let retried = tokio::time::timeout(std::time::Duration::from_secs(60), async {
        let id = keys::parse_account_uuid(uuid)?;
        let mut db = open_wallet_db_for_read(path, bonsai_network())?;
        rebroadcast_pending(path, client, url, &mut db, id).await
    })
    .await
    .unwrap_or_else(|_| Err("timed out".to_string()));
    if let Err(e) = retried {
        log::warn!("Quantum-Safe: rebroadcast deferred to a later refresh: {e}");
    }
}

/// What provisions an account's next Bonsai keys during discovery.
enum KeySource {
    Seed(SecretVec<u8>),
    /// The paired Ledger, whose Zcash app reported this version.
    #[cfg(feature = "bonsai-hardware")]
    Ledger(String),
}

/// Discovers `uuid`'s Bonsai receipts, provisioning keys from `source`. Without a
/// source, provisions from stored hardware keys, then returns the key range discovery
/// stopped at for another signer to provide.
async fn refresh_inner(
    path: &str,
    client: &mut zcash_client_backend::proto::service::compact_tx_streamer_client::CompactTxStreamerClient<tonic::transport::Channel>,
    uuid: &str,
    source: Option<KeySource>,
) -> Result<Option<std::ops::Range<PqKeyIndex>>, String> {
    proposal_locks::require_active_session()?;
    schema(path)?;
    let id = keys::parse_account_uuid(uuid)?;
    let mut db = open_wallet_db_for_read(path, bonsai_network())?;
    let is_vault = db.get_account(id).map_err(error)?.is_some_and(|a| {
        keys::hardware_signer_kind(a.source()) == Some(keys::HardwareSignerKind::Vault)
    });
    if is_vault {
        vault::require_vault(path, bonsai_network(), id)?;
    } else {
        account(&db, id)?;
    }
    recover_unsigned(path, &mut db, id)?;
    // Network calls never hold Vizor's process-wide wallet write lock.
    loop {
        proposal_locks::require_active_session()?;
        match db
            .sync_pq_transparent_account(client, id, crate::wallet::confirmations_policy())
            .await
            .map_err(error)?
        {
            BonsaiSync::Complete(_) => {
                // Reconcile only after the SDK has completed receipt discovery.
                // Later discovery keys never replace the external receiver.
                if let Err(e) = keys::receive_bonsai_address(path, bonsai_network(), uuid, None) {
                    log::warn!("Quantum-Safe receive address preparation: {e}");
                }
                legacy_recovery::enqueue(path, &mut db, id)?;
                return Ok(None);
            }
            BonsaiSync::Provision(range) => {
                if is_vault {
                    if !vault::provision_shared(path, bonsai_network(), &mut db, id, range.clone())?
                    {
                        return Ok(Some(range));
                    }
                    continue;
                }
                let seed = match source.as_ref() {
                    Some(KeySource::Seed(seed)) => seed,
                    #[cfg(feature = "bonsai-hardware")]
                    Some(KeySource::Ledger(app_version)) => {
                        tokio::task::block_in_place(|| {
                            ledger::provision(path, &mut db, id, range, Some(app_version))
                        })?
                        .then_some(())
                        .ok_or("Not a Ledger account")?;
                        continue;
                    }
                    None => {
                        #[cfg(feature = "bonsai-hardware")]
                        if ledger::provision(path, &mut db, id, range.clone(), None)?
                            || keystone::provision_stored(path, &mut db, id, range.clone())?
                        {
                            continue;
                        }
                        // Partial coverage cannot establish that the inputs remain unspent.
                        // Retain signed bytes until the signer completes discovery.
                        return Ok(Some(range));
                    }
                };
                verify_seed(&db, id, seed)?;
                let mut signer =
                    SeedPqSigner::new(seed, &bonsai_network(), target(&db)?).map_err(error)?;
                with_wallet_db_write_lock("bonsai.provision", || {
                    proposal_locks::require_active_session()?;
                    db.provision_pq_transparent_keys(id, &mut signer, range)
                        .map_err(error)
                })?;
            }
        }
    }
}

fn recover_unsigned(path: &str, db: &mut WalletDatabase, id: AccountUuid) -> Result<(), String> {
    // A dropped future may never deliver its error to the caller that normally
    // discards it. Retry that same idempotent cleanup outside both locks. The
    // SDK only cancels unsigned drafts, preserving signed bytes for rebroadcast.
    let abandoned = REQUESTS
        .lock()
        .map_err(error)?
        .iter()
        .filter(|(_, r)| r.state == RequestState::DiscardOnly && r.path == path && r.account == id)
        .map(|(&handle, r)| (handle, r.flow.clone()))
        .collect::<Vec<_>>();
    for (handle, flow) in abandoned {
        if let Err(e) = super::pczt::discard_proposal(handle, &flow) {
            log::warn!("Quantum-Safe draft cleanup deferred: {e}");
        }
    }
    with_wallet_db_write_lock("bonsai.recover_unsigned", || {
        let active = REQUESTS
            .lock()
            .map_err(error)?
            .values()
            .map(|r| r.durable_id)
            .collect::<std::collections::HashSet<_>>();
        let conn = open_wallet_raw_conn_with_timeout(path, READ_DB_BUSY_TIMEOUT)?;
        let mut stmt=conn.prepare("SELECT m.proposal_id,p.id IS NOT NULL FROM ext_vizor_bonsai_payments m LEFT JOIN pq_transparent_proposals p ON p.id=m.proposal_id
            WHERE m.account_uuid=?1 AND m.txid IS NULL AND p.signed_tx IS NULL").map_err(error)?;
        let drafts = stmt
            .query_map([id.expose_uuid()], |r| {
                Ok((r.get::<_, Uuid>(0)?, r.get::<_, bool>(1)?))
            })
            .map_err(error)?
            .collect::<Result<Vec<_>, _>>()
            .map_err(error)?;
        for (proposal, exists) in drafts {
            if active.contains(&proposal) {
                continue;
            }
            if !exists || db.cancel_pq_transparent_payment(proposal).map_err(error)? {
                tex::release(&conn, proposal)?;
                conn.execute(
                    "DELETE FROM ext_vizor_bonsai_payments WHERE proposal_id=?1",
                    [proposal],
                )
                .map_err(error)?;
            }
        }
        let mut stmt=conn.prepare("SELECT p.id FROM pq_transparent_proposals p JOIN accounts a ON a.id=p.account_id WHERE a.uuid=?1 AND p.signed_tx IS NULL
            AND NOT EXISTS(SELECT 1 FROM ext_vizor_bonsai_payments m WHERE m.proposal_id=p.id)").map_err(error)?;
        let orphaned = stmt
            .query_map([id.expose_uuid()], |r| r.get::<_, Uuid>(0))
            .map_err(error)?
            .collect::<Result<Vec<_>, _>>()
            .map_err(error)?;
        for proposal in orphaned {
            if !active.contains(&proposal) {
                db.cancel_pq_transparent_payment(proposal).map_err(error)?;
            }
        }
        Ok(())
    })
}

/// Resubmits `id`'s payments awaiting rebroadcast once their broadcast check passes.
/// With Tor on, each payment's check and broadcast use their own circuit to `url`, as a
/// new payment's do; otherwise they use `client`. A network failure skips that payment.
async fn rebroadcast_pending(
    path: &str,
    client:&mut zcash_client_backend::proto::service::compact_tx_streamer_client::CompactTxStreamerClient<tonic::transport::Channel>,
    url: &str,
    db: &mut WalletDatabase,
    id: AccountUuid,
) -> Result<(), String> {
    // Like legacy resubmission, skip payments that can no longer be mined at the next block.
    let Some(tip) = db.chain_height().map_err(error)? else {
        return Ok(());
    };
    let conn = open_wallet_raw_conn_with_timeout(path, READ_DB_BUSY_TIMEOUT)?;
    let mut stmt = conn
        .prepare(&format!("SELECT m.proposal_id {AWAITING_REBROADCAST}"))
        .map_err(error)?;
    let pending = stmt
        .query_map(params![id.expose_uuid(), u32::from(tip)], |r| {
            r.get::<_, Uuid>(0)
        })
        .map_err(error)?
        .collect::<Result<Vec<_>, _>>()
        .map_err(error)?;
    drop(stmt);
    for proposal in pending {
        proposal_locks::require_active_session()?;
        if keys::get_verified_vault_signing_account(
            path,
            bonsai_network(),
            &id.expose_uuid().to_string(),
        )?
        .is_none()
        {
            account(db, id)?;
        }
        // Like legacy resubmission, so the payment can't be linked to the sync's traffic.
        let mut isolated = None;
        if crate::network_privacy::is_tor_desired() {
            match crate::wallet::sync_engine::open_isolated_lwd_channel(url).await {
                Ok(channel) => isolated = Some(channel),
                Err(e) => {
                    log::warn!("Quantum-Safe: rebroadcast failed in transit: {e}");
                    continue;
                }
            }
        }
        let channel = match isolated.as_mut() {
            Some(isolated) => isolated,
            None => &mut *client,
        };
        let live = match crate::wallet::sync_engine::get_latest_block(channel).await {
            Ok(live) => live,
            Err(e) => {
                log::warn!("Quantum-Safe: rebroadcast failed in transit: {e}");
                continue;
            }
        };
        if require_live_index(path, id, &live).is_err() {
            continue;
        }
        let raw = match db
            .pq_transparent_payment_for_broadcast_on_branch(
                proposal,
                next_block_branch(&live),
                channel,
            )
            .await
        {
            Ok(raw) => raw,
            Err(e) => {
                log::warn!("Quantum-Safe: payment not rebroadcast: {e}");
                continue;
            }
        };
        if crate::wallet::sync_engine::check_broadcast_branch(channel, bonsai_network(), &raw)
            .await
            .is_err()
        {
            continue;
        }
        let tx = Transaction::read(raw.as_slice(), zcash_protocol::consensus::BranchId::Nu8)
            .map_err(error)?;
        let conn = open_wallet_raw_conn_with_timeout(path, READ_DB_BUSY_TIMEOUT)?;
        conn.execute(
            "UPDATE ext_vizor_bonsai_payments SET txid=?2,last_attempt=unixepoch() WHERE proposal_id=?1",
            params![proposal,hex::encode(tx.txid().as_ref())],
        )
        .map_err(error)?;
        match crate::wallet::sync_engine::send_transaction_with_status(channel, &raw).await {
            Ok(response) => match super::broadcast::send_response_rejection_error(&response) {
                None => {
                    mark_submitted(&conn, proposal)?;
                }
                Some(rejection) => log::warn!("Quantum-Safe: rebroadcast failed: {rejection}"),
            },
            Err(e) => log::warn!("Quantum-Safe: rebroadcast failed in transit: {e}"),
        }
    }
    tex::hand_off_pending(path, client, url, id, tip).await
}

fn verify_seed(
    db: &WalletDatabase,
    id: AccountUuid,
    seed: &SecretVec<u8>,
) -> Result<zip32::fingerprint::SeedFingerprint, String> {
    let a = db
        .get_account(id)
        .map_err(error)?
        .ok_or("Account not found")?;
    let origin = a.source().key_derivation().ok_or("Missing derivation")?;
    let Some(fingerprint) = zip32::fingerprint::SeedFingerprint::from_seed(seed.expose_secret())
    else {
        return Err("The unlocked seed belongs to another wallet".into());
    };
    if &fingerprint != origin.seed_fingerprint() {
        return Err("The unlocked seed belongs to another wallet".into());
    }
    Ok(fingerprint)
}

fn pq_value(coin: &SelectedCoin) -> u64 {
    match coin {
        SelectedCoin::PqTransparent { coin, .. } => coin.value().into_u64(),
        _ => 0,
    }
}

/// The coins of a payment, Quantum-Safe ones first, with what proves and signs them.
#[derive(Clone, Default)]
pub(super) struct Inputs {
    pub(super) selected: Vec<SelectedCoin>,
    pub(super) funding: Vec<Transaction>,
    pub(super) legacy: Vec<(TransparentKeyScope, NonHardenedChildIndex)>,
    pub(super) pq_keys: Vec<zakura_pq_keys::PqPublicKeyRecord>,
    pub(super) locks: Vec<OutputRef>,
}

impl Inputs {
    /// Sorts the Quantum-Safe coins, largest first. Only for a source without legacy coins.
    fn largest_pq_first(&mut self) {
        let mut coins = self
            .selected
            .drain(..)
            .zip(self.funding.drain(..))
            .zip(self.pq_keys.drain(..))
            .collect::<Vec<_>>();
        coins.sort_by_key(|((coin, _), _)| std::cmp::Reverse(pq_value(coin)));
        for ((coin, funding), key) in coins {
            self.selected.push(coin);
            self.funding.push(funding);
            self.pq_keys.push(key);
        }
    }

    /// Keeps only the coins at `indices`, in that order. Quantum-Safe ones must come first.
    pub(super) fn take_only(&mut self, indices: &[usize]) {
        let first_legacy = self.pq_keys.len();
        let pq = indices.iter().filter(|&&index| index < first_legacy);
        self.pq_keys = pq.map(|&index| self.pq_keys[index]).collect();
        let legacy = indices.iter().filter_map(|i| i.checked_sub(first_legacy));
        (self.legacy, self.locks) = legacy
            .map(|index| (self.legacy[index], self.locks[index]))
            .unzip();
        (self.selected, self.funding) = (indices.iter())
            .map(|&index| (self.selected[index].clone(), self.funding[index].clone()))
            .unzip();
    }

    /// Whether `others` has all these coins.
    pub(super) fn are_in(&self, others: &Self) -> bool {
        let outpoints = |coins: &[SelectedCoin]| -> Vec<OutPoint> {
            let coins = coins.iter().filter_map(|coin| match coin {
                SelectedCoin::Legacy { outpoint, .. }
                | SelectedCoin::PqTransparent { outpoint, .. } => Some(outpoint.clone()),
                _ => None,
            });
            coins.collect()
        };
        let others = outpoints(&others.selected);
        (outpoints(&self.selected).iter()).all(|coin| others.contains(coin))
    }

    /// Keeps only the coin at `index` in a single-pool selection.
    fn keep(&mut self, index: usize) {
        self.selected.swap(0, index);
        self.funding.swap(0, index);
        if self.pq_keys.is_empty() {
            self.legacy.swap(0, index);
            self.locks.swap(0, index);
        } else {
            self.pq_keys.swap(0, index);
        }
        self.truncate(1);
    }
    fn truncate(&mut self, count: usize) {
        let pq = self.pq_keys.len();
        self.selected.truncate(count);
        self.funding.truncate(count);
        self.pq_keys.truncate(count.min(pq));
        self.legacy.truncate(count.saturating_sub(pq));
        self.locks.truncate(count.saturating_sub(pq));
    }
}

/// Bytes `round::request` may add to a quoted Ironwood PCZT before Vault
/// gets it: IO finalization and an own Quantum-Safe output's key origin.
const VAULT_REQUEST_ROOM: usize = 4 * 1024;

/// A hardware wallet that signs an account's Quantum-Safe payments. Each signs only so
/// many coins in one payment. A build without `bonsai-hardware` has only Vizor Vault.
#[derive(Clone, Copy)]
enum Device {
    #[cfg(feature = "bonsai-hardware")]
    Keystone,
    #[cfg(feature = "bonsai-hardware")]
    Ledger,
    /// Vizor Vault's Ironwood round. Its Quantum-Safe payments pick coins in
    /// `vault::select_coins`; only Ironwood funding quotes against this.
    VizorVault,
}

impl Device {
    /// The device that signs `id`'s payments, or `None` when Vizor signs them.
    fn of(db: &WalletDatabase, id: AccountUuid) -> Result<Option<Self>, String> {
        let signer = db
            .get_account(id)
            .map_err(error)?
            .and_then(|account| keys::hardware_signer_kind(account.source()));
        if signer == Some(keys::HardwareSignerKind::Vault) {
            return Ok(Some(Self::VizorVault));
        }
        #[cfg(feature = "bonsai-hardware")]
        if keystone::is_keystone(db, id)? {
            return Ok(Some(Self::Keystone));
        }
        #[cfg(feature = "bonsai-hardware")]
        if ledger::account_index(db, id)?.is_some() {
            return Ok(Some(Self::Ledger));
        }
        let _ = (db, id);
        Ok(None)
    }

    /// Whether the device signs `pczt` in one payment. With `change_room`, it must also
    /// have room for the change output a smaller amount over the same coins adds.
    fn signs(self, pczt: &Pczt, change_room: bool) -> bool {
        #[cfg(not(feature = "bonsai-hardware"))]
        let _ = (pczt, change_room);
        match self {
            #[cfg(feature = "bonsai-hardware")]
            Self::Keystone => keystone::signs(pczt, change_room),
            // Ledger limits transparent inputs and shielded actions separately.
            #[cfg(feature = "bonsai-hardware")]
            Self::Ledger => {
                pczt.ironwood_bundle().is_ok_and(|bundle| {
                    bundle.is_none_or(|b| {
                        b.actions().len()
                            <= crate::wallet::ledger::limits::MAX_SHIELDED_ACTIONS_PER_POOL
                    })
                }) && pczt.pq_transparent().inputs().len()
                    <= crate::wallet::ledger::bonsai::MAX_PQ_INPUTS
                    && pczt.transparent().inputs().len()
                        <= crate::wallet::ledger::limits::MAX_TRANSPARENT_INPUTS
                    && (pczt.transparent().inputs().is_empty()
                        || pczt.pq_transparent().inputs().is_empty())
            }
            // One Vault round carries one Ironwood original of at most
            // `MAX_PCZT_BYTES` and `MAX_ACTIONS_PER_POOL` actions. The quote is
            // measured before `round::request` finalizes it and may add the
            // own-key origin, so it keeps `VAULT_REQUEST_ROOM` spare.
            Self::VizorVault => {
                pczt.ironwood_bundle().is_ok_and(|bundle| {
                    bundle.is_none_or(|b| {
                        b.actions().len()
                            <= vizor_vault_protocol::signing_limits::MAX_ACTIONS_PER_POOL
                    })
                }) && pczt.serialize().len() + VAULT_REQUEST_ROOM
                    <= vizor_vault_protocol::MAX_PCZT_BYTES
            }
        }
    }

    /// The device's name, as messages show it.
    fn name(self) -> &'static str {
        match self {
            #[cfg(feature = "bonsai-hardware")]
            Self::Keystone => "Keystone",
            #[cfg(feature = "bonsai-hardware")]
            Self::Ledger => "Ledger",
            Self::VizorVault => "Vizor Vault",
        }
    }
}

/// Quotes a payment of `amount` from the shortest prefix of `source` that covers it, or
/// a Max payment (`None`) from every coin, and drops the coins it leaves unspent.
///
/// Vault Max previews the full balance when it fits both the device and relay limits. Otherwise
/// it offers the highest net amount the device can sign, preferring fewer inputs on ties.
/// When a `device` signs, ordinary Max spends the longest prefix whose payment the device signs
/// with room for change, so every smaller amount it covers fits too, and an amount that
/// needs more coins is refused with [`FailureCode::QuantumSafeSignerLimit`].
fn select_quote(
    source: &mut Inputs,
    amount: Option<Zatoshis>,
    device: Option<Device>,
    max_scope: MaxScope,
    quote: impl Fn(&[SelectedCoin], PaymentAmount) -> Result<QuotedPayment, payment::PaymentError>,
) -> Result<QuotedPayment, WalletFailure> {
    let failed = |e: payment::PaymentError| format!("Quantum-Safe payment: {e:?}").into();
    let insufficient = || "Not enough Quantum-Safe or transparent funds".into();
    // A longer prefix never needs less room, so the first one that doesn't fit ends the
    // search. A prefix too small to pay its own fee may still precede one that fits.
    let signable_max = |device: Device| {
        let mut best: Option<(usize, QuotedPayment)> = None;
        for end in 1..=source.selected.len() {
            match quote(&source.selected[..end], PaymentAmount::Max) {
                Ok(q) if device.signs(&q.pczt, true) => {
                    // An extra input can cost more than it adds. The first prefix
                    // reaching the best net amount also quotes it exactly without
                    // change. Keep ordinary Send's longest-prefix selection.
                    if max_scope == MaxScope::Signable
                        || best
                            .as_ref()
                            .is_none_or(|(_, prev)| q.recipient_value > prev.recipient_value)
                    {
                        best = Some((end, q));
                    }
                }
                Err(payment::PaymentError::TooLarge) if best.is_some() => break,
                Ok(_) => break,
                Err(payment::PaymentError::InsufficientFunds) => {}
                Err(e) => return Err(failed(e)),
            }
        }
        best.ok_or_else(insufficient)
    };
    let Some(value) = amount else {
        let all = quote(&source.selected, PaymentAmount::Max);
        let Some(device) = device else {
            return all.map_err(failed);
        };
        // A large wallet can exceed the transaction size limit before we get
        // a PCZT to check against the device. Try smaller prefixes in that case.
        match all {
            Ok(q) if device.signs(&q.pczt, max_scope == MaxScope::Signable) => return Ok(q),
            Ok(_) | Err(payment::PaymentError::TooLarge) => {}
            Err(e) => return Err(failed(e)),
        }
        let (end, max) = signable_max(device)?;
        if max_scope == MaxScope::Vault {
            // Include the device name so Vault can explain the cap before review.
            return Err(signer_limit(device, end, source.selected.len(), &max));
        }
        source.truncate(end);
        return Ok(max);
    };
    for end in 1..=source.selected.len() {
        match quote(&source.selected[..end], PaymentAmount::Exact(value)) {
            Ok(q) => {
                if let Some(device) = device.filter(|d| !d.signs(&q.pczt, false)) {
                    let (coins, max) = signable_max(device)?;
                    return Err(signer_limit(device, coins, end, &max));
                }
                source.truncate(end);
                return Ok(q);
            }
            Err(payment::PaymentError::InsufficientFunds) => {}
            Err(e) => return Err(failed(e)),
        }
    }
    Err(insufficient())
}

/// A payment needing `needed` coins could not be quoted or signed.
/// The suggested payment `max` uses `coins` inputs.
fn signer_limit(device: Device, coins: usize, needed: usize, max: &QuotedPayment) -> WalletFailure {
    signer_limit_for(device.name(), coins, needed, max)
}

fn signer_limit_for(
    device: &'static str,
    coins: usize,
    needed: usize,
    max: &QuotedPayment,
) -> WalletFailure {
    limit_failure(SignerLimit {
        device,
        coins: u32::try_from(coins).unwrap_or(u32::MAX),
        needed: u32::try_from(needed).unwrap_or(u32::MAX),
        sendable_zatoshi: max.recipient_value.into_u64(),
    })
}

/// The refusal [`signer_limit`] describes, offering `limit.sendable_zatoshi`.
fn limit_failure(limit: SignerLimit) -> WalletFailure {
    let (whole, fraction) = (
        limit.sendable_zatoshi / 100_000_000,
        limit.sendable_zatoshi % 100_000_000,
    );
    let amount = format!("{whole}.{fraction:08}");
    let ticker = match bonsai_network().network_type() {
        zcash_protocol::consensus::NetworkType::Main => "ZEC",
        _ => "TAZ",
    };
    WalletFailure::coded(
        FailureCode::QuantumSafeSignerLimit(limit),
        format!(
            "Your {} can sign up to {} coins in one payment. This one needs {}. You can send \
             up to {} {ticker} now.",
            limit.device,
            limit.coins,
            limit.needed,
            amount.trim_end_matches('0').trim_end_matches('.'),
        ),
    )
}

/// The account's spendable coins from the chosen sources. Coins from coinbase transactions
/// are left out unless `include_coinbase`: consensus lets them fund only a transaction
/// without legacy or PQ transparent outputs.
fn inputs_with_source(
    path: &str,
    db: &WalletDatabase,
    id: AccountUuid,
    height: BlockHeight,
    include_pq: bool,
    include_legacy: bool,
    include_coinbase: bool,
) -> Result<Inputs, String> {
    let mut result = Inputs::default();
    // This API verifies the outpoint, raw funding transaction, key and commitment together.
    for coin in if include_pq {
        spendable_coins(path, id, height)?
    } else {
        vec![]
    } {
        if coin.funding.is_coinbase() && !include_coinbase {
            continue;
        }
        result.pq_keys.push(coin.key);
        result.funding.push(coin.funding);
        result.selected.push(SelectedCoin::PqTransparent {
            outpoint: coin.outpoint,
            coin: coin.output,
            public_key: coin.key.public_key,
            origin: key_origin(db, id, &coin.key)?,
        });
    }
    if !include_legacy {
        return Ok(result);
    }
    let receivers = db
        .get_transparent_receivers(id, true, false)
        .map_err(error)?;
    let addresses = receivers.keys().copied().collect::<Vec<_>>();
    // Use the same authority checks and confirmation/lock policy as ordinary transparent spends.
    let balances =
        transactions::get_wallet_balance(path, bonsai_network(), &id.expose_uuid().to_string())?;
    if balances.transparent_authority != transactions::TransparentBalanceAuthority::Current {
        return Ok(result);
    }
    let outputs = db
        .get_spendable_transparent_outputs_for_addresses(
            &addresses,
            height.into(),
            crate::wallet::confirmations_policy(),
            CoinbaseFilter::AllTransparentOutputs,
            LockFilter::Policy(&LockedInputPolicy::default()),
        )
        .map_err(error)?;
    add_transparent(&mut result, db, id, outputs, &receivers, include_coinbase)?;
    Ok(result)
}

/// Adds the transparent `outputs` that account `id` received at `receivers` to `result`.
/// Skips one that the wallet can't derive the key or hasn't stored the transaction of.
pub(super) fn add_transparent(
    result: &mut Inputs,
    db: &WalletDatabase,
    id: AccountUuid,
    outputs: Vec<WalletTransparentOutput<AccountUuid>>,
    receivers: &HashMap<TransparentAddress, TransparentAddressMetadata>,
    include_coinbase: bool,
) -> Result<(), String> {
    let ufvk = db.get_unified_full_viewing_keys().map_err(error)?;
    let key = ufvk
        .get(&id)
        .and_then(|v| v.p2pkh())
        .ok_or("Missing transparent viewing key")?;
    for output in outputs {
        let Some(metadata) = receivers.get(output.recipient_address()) else {
            continue;
        };
        let (Some(scope), Some(index)) = (metadata.scope(), metadata.address_index()) else {
            continue;
        };
        let public_key = key.derive_address_pubkey(scope, index).map_err(error)?;
        let point = output.outpoint().clone();
        let Some(funding) = db.get_transaction(*point.txid()).map_err(error)? else {
            continue;
        };
        if funding.is_coinbase() && !include_coinbase {
            continue;
        }
        result.locks.push(OutputRef::new(
            *point.txid(),
            PoolType::Transparent,
            point.n(),
        ));
        result.legacy.push((scope, index));
        result.funding.push(funding);
        result.selected.push(SelectedCoin::Legacy {
            outpoint: point,
            coin: output.txout().clone(),
            public_key,
        });
    }
    Ok(())
}

/// The coins that account `id` can shield from NU9 on in a transaction at `height`.
pub(super) fn coins_to_shield(
    path: &str,
    db: &WalletDatabase,
    id: AccountUuid,
    height: BlockHeight,
    sources: Sources,
) -> Result<Inputs, String> {
    if sources.quantum_safe {
        require_index(path, id, height)?;
    }
    let (pq, transparent) = (sources.quantum_safe, sources.transparent);
    inputs_with_source(path, db, id, height, pq, transparent, true)
}

const SYNC_REQUIRED: &str = "Sync Quantum-Safe funds before sending";
const TIP_MISMATCH: &str = "Quantum-Safe node and indexed wallet tips differ; sync before sending";

fn require_index(path: &str, id: AccountUuid, height: BlockHeight) -> Result<(), String> {
    use zcash_client_sqlite::wallet::pq_transparent::PqTransparentBalanceStatus;
    let mut db = crate::wallet::db::open_wallet_db_readonly_with_timeout(
        path,
        bonsai_network(),
        READ_DB_BUSY_TIMEOUT,
    )?;
    match db
        .pq_transparent_balance(id, crate::wallet::confirmations_policy())
        .map_err(error)?
    {
        PqTransparentBalanceStatus::Complete(b)
            if b.tip.height.checked_add(1) == Some(u64::from(u32::from(height))) =>
        {
            Ok(())
        }
        _ => Err(SYNC_REQUIRED.into()),
    }
}

fn require_live_index(
    path: &str,
    id: AccountUuid,
    live: &zcash_client_backend::proto::service::BlockId,
) -> Result<(), String> {
    let height = u32::try_from(live.height)
        .map_err(error)?
        .checked_add(1)
        .ok_or("Invalid chain height")?;
    require_index(path, id, height.into())?;
    let conn = open_readonly_conn(path)?;
    // Discovery can index the live tip before the wallet scans that block.
    let Some(hash) = conn
        .query_row(
            "SELECT hash FROM blocks WHERE height=?1",
            [live.height],
            |r| r.get::<_, Vec<u8>>(0),
        )
        .optional()
        .map_err(error)?
    else {
        return Err(SYNC_REQUIRED.into());
    };
    if live.hash.len() != 32 || live.hash != hash {
        return Err(TIP_MISMATCH.into());
    }
    Ok(())
}

/// Which coins may fund a payment. Ledger accounts never mix the two sources.
#[derive(Clone, Copy, PartialEq, Eq)]
enum Funding {
    Automatic,
    Legacy,
    Pq,
}

impl From<Funding> for Sources {
    fn from(funding: Funding) -> Self {
        Self {
            quantum_safe: funding != Funding::Legacy,
            transparent: funding != Funding::Pq,
        }
    }
}

/// Vault reports a capped quote with its signer limit. Ordinary Send
/// returns the signable quote directly and reserves room for change.
#[derive(Clone, Copy, PartialEq, Eq)]
enum MaxScope {
    Signable,
    Vault,
}

/// Refuses a payment to a shielded address from NU9 on, when nodes no longer take the
/// Ironwood actions that this module builds. A software account's payment to itself never gets
/// here, see [`shield`].
fn refuse_shielding_after_nu9(
    recipient: &Destination,
    height: BlockHeight,
    hardware: bool,
) -> Result<(), WalletFailure> {
    if !matches!(recipient, Destination::Ironwood { .. })
        || !bonsai_network().is_nu_active(NetworkUpgrade::Nu9, height)
    {
        return Ok(());
    }
    if hardware {
        return Err(super::key_switch::hardware_shielding_refusal());
    }
    Err(WalletFailure::coded(
        FailureCode::ShieldingAfterNu9,
        "From NU9 on these funds can only move to the account's own shielded address",
    ))
}

fn plan(
    path: &str,
    uuid: &str,
    to: &str,
    amount: Option<u64>,
    reserve: Option<&str>,
    funding: Funding,
    max_scope: MaxScope,
) -> Result<(QuotedPayment, Option<u64>, usize), WalletFailure> {
    proposal_locks::require_active_session()?;
    if reserve.is_some() {
        schema(path)?;
    }
    let mut db = if reserve.is_some() {
        open_wallet_db_for_read(path, bonsai_network())?
    } else {
        crate::wallet::db::open_wallet_db_readonly_with_timeout(
            path,
            bonsai_network(),
            READ_DB_BUSY_TIMEOUT,
        )?
    };
    let id = keys::parse_account_uuid(uuid)?;
    let vault_account = keys::get_verified_vault_signing_account(path, bonsai_network(), uuid)?;
    if vault_account.is_none() {
        account(&db, id)?;
    }
    let height = target(&db)?;
    require_index(path, id, height)?;
    // Leg A pays the TEX's own P2PKH address until review reserves the ephemeral
    // address, which has the same size and so the same fee.
    let tex = tex::recipient(to)
        .map(|to| Ok::<_, String>((to, tex::fee(height)?)))
        .transpose()?;
    let recipient = match tex {
        Some((address, _)) => Destination::Legacy {
            network: bonsai_network().network_type(),
            address,
        },
        None => shielded::destination(&db, id, to, height)?,
    };
    let owner = db
        .get_account(id)
        .map_err(error)?
        .ok_or("Account not found")?;
    let hardware = keys::hardware_signer_kind(owner.source()).is_some();
    refuse_shielding_after_nu9(&recipient, height, hardware)?;
    let funding = if vault_account.is_some() {
        let capability = if tex.is_some() {
            SignerCapability::QuantumSafeToTex
        } else if funding == Funding::Legacy {
            if !matches!(recipient, Destination::PqTransparent(_)) {
                return Err("Select a Quantum-Safe recipient for transparent funding".into());
            }
            SignerCapability::QuantumSafeDeposit
        } else if matches!(recipient, Destination::Ironwood { .. })
            && shielded::owned(path, &db, id, &recipient)?
        {
            SignerCapability::QuantumSafeToOwnShielded
        } else if matches!(recipient, Destination::Legacy { .. })
            && shielded::owned(path, &db, id, &recipient)?
        {
            SignerCapability::QuantumSafeToOwnTransparent
        } else {
            SignerCapability::QuantumSafeSend
        };
        signer_capability::require(Some(keys::HardwareSignerKind::Vault), capability)?;
        if funding == Funding::Legacy {
            Funding::Legacy
        } else {
            Funding::Pq
        }
    } else {
        funding
    };
    let device = Device::of(&db, id)?;
    if tex.is_some() && funding != Funding::Pq {
        return Err("For TEX, withdraw to Shielded first.".into());
    }
    // Ledger funding sources are selected independently.
    #[cfg(feature = "bonsai-hardware")]
    let ledger = matches!(device, Some(Device::Ledger));
    #[cfg(not(feature = "bonsai-hardware"))]
    let ledger = false;
    if ledger && funding == Funding::Legacy && !matches!(recipient, Destination::PqTransparent(_)) {
        return Err("Select a Quantum-Safe recipient for transparent funding".into());
    }
    let mut value = amount.map(Zatoshis::from_u64).transpose().map_err(error)?;
    if let (Some(v), Some((_, fee))) = (value, tex) {
        value = Some((v + fee).ok_or("Amount overflow")?);
    }
    let fee_rule = shielded::rule(height)?;
    let select = |include_coinbase: bool| -> Result<(Inputs, QuotedPayment), WalletFailure> {
        let mut source = inputs_with_source(
            path,
            &db,
            id,
            height,
            funding != Funding::Legacy,
            funding != Funding::Pq && (!ledger || funding == Funding::Legacy),
            include_coinbase,
        )?;
        if source.selected.is_empty() {
            return Err("Not enough Quantum-Safe or transparent funds".into());
        }
        // PQ inputs use the SDK's spent-key change. A legacy-only selection
        // quotes an input receiver until the final change policy is known.
        let price = |selected: &[SelectedCoin], payment_amount| {
            let change = selected.iter().find_map(|coin| match coin {
                SelectedCoin::Legacy { public_key, .. } => Some(Change::Legacy {
                    network: bonsai_network().network_type(),
                    address: transparent::address::TransparentAddress::from_pubkey(public_key),
                }),
                _ => None,
            });
            payment::propose(
                &bonsai_network(),
                height,
                selected,
                &recipient,
                payment_amount,
                payment::spent_key_change(bonsai_network().network_type(), selected)?
                    .is_none()
                    .then_some(change.as_ref())
                    .flatten(),
                &fee_rule,
            )
        };
        let quote = if vault_account.is_some() {
            vault::select_coins(&mut source, value, price)
        } else {
            select_quote(&mut source, value, device, max_scope, price)
        }
        .map_err(|failure| match (tex, failure.code) {
            // The TEX receives the limit's leg A amount less leg B's fee.
            (Some((_, fee)), Some(FailureCode::QuantumSafeSignerLimit(limit))) => {
                limit_failure(SignerLimit {
                    sendable_zatoshi: limit.sendable_zatoshi.saturating_sub(fee.into_u64()),
                    ..limit
                })
            }
            _ => failure,
        })?;
        Ok((source, quote))
    };
    // A payment to an Ironwood address that leaves no change has no transparent output,
    // so it may spend coinbase coins. Any other payment, or one that needs change, uses
    // the other coins.
    let (mut source, mut quote) = match select(matches!(recipient, Destination::Ironwood { .. }))? {
        (source, quote)
            if quote.change_value.is_positive()
                && source.funding.iter().any(|tx| tx.is_coinbase()) =>
        {
            select(false)?
        }
        selected => selected,
    };
    // Validate ordinary Vault requests at quote time, including QR size limits.
    // TEX needs the ephemeral address allocated at review below.
    let mut vault = None;
    if let (Some(account), None) = (&vault_account, tex) {
        #[cfg(test)]
        {
            quote.pczt = vault::edit_parent_for_test(quote.pczt, height);
        }
        quote.pczt =
            vault::describe::describe(path, &db, id, height, &recipient, &source, quote.pczt)?;
        vault = Some(vault::round::payment_round(
            account,
            &quote.pczt.serialize(),
            None,
        )?);
    }
    #[cfg(feature = "bonsai-hardware")]
    if keystone::is_keystone(&db, id)?
        && matches!(recipient, Destination::Ironwood { .. })
        && source.pq_keys.is_empty()
    {
        return Err("Keystone requires a Quantum-Safe input to send to Ironwood".into());
    }
    let pq_count = source.pq_keys.len();
    // The TEX receives what leg A pays the ephemeral address, less leg B's fee.
    let funded = quote.recipient_value;
    if let Some((_, fee)) = tex {
        quote.recipient_value = (funded - fee).ok_or("Not enough to pay the TEX fee")?;
        quote.fee = (quote.fee + fee).ok_or("Fee overflow")?;
        recipient
            .check_dust(quote.recipient_value)
            .map_err(|e| format!("Quantum-Safe payment: {e:?}"))?;
    }
    let Some(flow) = reserve else {
        return Ok((quote, None, pq_count));
    };
    if flow.is_empty() {
        return Err("Send flow id is required".into());
    }
    let source_pool = match (source.pq_keys.is_empty(), source.legacy.is_empty()) {
        (true, _) => "transparent",
        (_, true) => "quantum_safe",
        _ => "mixed",
    };
    let recipient_owned = tex.is_none() && shielded::owned(path, &db, id, &recipient)?;
    // An ordinary Vault request, own-address payments included, is final
    // here: it passes Vault's bounded output and review checks before
    // anything durable is stored.
    if let (Some(account), Some(request), None) = (&vault_account, &vault, tex) {
        vault::round::review(account, request.signing_request())?;
    }
    let stage = Uuid::new_v4();
    let mut draft = DraftReservation {
        path,
        stage,
        durable: None,
        handle: None,
        committed: false,
    };
    let write_conn = open_wallet_raw_conn_with_timeout(path, READ_DB_BUSY_TIMEOUT)?;
    write_conn.execute("INSERT INTO ext_vizor_bonsai_payments(proposal_id,account_uuid,address,value,fee,owner_process,source_pool,recipient_owned,expiry_height) VALUES (?1,?2,?3,?4,?5,?6,?7,?8,?9)",
        params![stage,id.expose_uuid(),to,quote.recipient_value.into_u64(),quote.fee.into_u64(),PROCESS.as_str(),source_pool,recipient_owned,u32::from(quote.pczt.expiry_height())]).map_err(error)?;
    write_conn
        .execute(
            "UPDATE ext_vizor_bonsai_payments SET recipient_pool=?2 WHERE proposal_id=?1",
            params![stage, shielded::pool(&recipient)],
        )
        .map_err(error)?;
    let leg = match tex {
        Some((to, fee)) => {
            let leg = tex::reserve(&mut db, id, to, quote.recipient_value, fee)?;
            write_conn
                .execute(
                    "UPDATE ext_vizor_bonsai_payments SET ephemeral=?2 WHERE proposal_id=?1",
                    params![
                        stage,
                        zcash_keys::address::Address::Transparent(leg.ephemeral)
                            .encode(&bonsai_network())
                    ],
                )
                .map_err(error)?;
            let ephemeral = Destination::Legacy {
                network: bonsai_network().network_type(),
                address: leg.ephemeral,
            };
            // Funding::Pq inputs return change to a spent key, so leg A takes no caller change.
            quote.pczt = payment::propose(
                &bonsai_network(),
                height,
                &source.selected,
                &ephemeral,
                PaymentAmount::Exact(funded),
                None,
                &fee_rule,
            )
            .map_err(|e| format!("Quantum-Safe payment: {e:?}"))?
            .pczt;
            #[cfg(test)]
            {
                quote.pczt = vault::edit_parent_for_test(quote.pczt, height);
            }
            // Bind the standard v5 TEX payment to the reserved output of
            // the v7 funding transaction before requesting joint approval.
            if let Some(account) = &vault_account {
                quote.pczt = vault::describe::describe(
                    path, &db, id, height, &ephemeral, &source, quote.pczt,
                )?;
                let child = vault::linked_tex::child(&mut db, id, &leg, &quote.pczt, height)?;
                let request =
                    vault::round::payment_round(account, &quote.pczt.serialize(), Some(&child))?;
                // A linked TEX request exists only once its ephemeral address
                // is reserved, so it is checked here. A refusal drops the
                // draft, which deletes the stage row and returns the address;
                // a cleanup that cannot run is left to startup recovery.
                vault::round::review(account, request.signing_request())?;
                vault = Some(request);
            }
            Some(leg)
        }
        None => None,
    };
    let mut change_index = None;
    if quote.change_value.is_positive() && funding != Funding::Legacy && !source.pq_keys.is_empty()
    {
        // Verify the same input key the wallet chose for change before signing.
        let (_, origin) =
            payment::spent_key_change(bonsai_network().network_type(), &source.selected)
                .map_err(|e| format!("Invalid PQ transparent input: {e:?}"))?
                .ok_or("Missing PQ transparent change key")?;
        let (_, index) = external_pq_key(&origin).ok_or("Invalid PQ transparent change origin")?;
        change_index = Some(index);
    }
    let legacy_deposit = source_pool == "transparent"
        && matches!(recipient, Destination::PqTransparent(_))
        && quote.change_value.is_positive();
    // Vault already reviewed the exact input-change PCZT above. Replacing
    // its output would invalidate the request bound to that review.
    // Keystone shows a fresh address as another payee. Keep the quoted input
    // address until a firmware update can verify and label internal change.
    let input_change = match device {
        #[cfg(feature = "bonsai-hardware")]
        Some(Device::Keystone) if legacy_deposit => {
            Some(LegacyChange::KeystoneInput(quote.change_value))
        }
        _ => None,
    };
    let (durable_id, quote, legacy_change) =
        if legacy_deposit && input_change.is_none() && vault.is_none() {
            use zcash_client_sqlite::error::PqTransparentWalletError;
            let (durable, payment, index) = db
                .reserve_legacy_change_for_review(id, |address| {
                    let invalid = || PqTransparentWalletError::InvalidSigningRequest;
                    let payment = payment::propose(
                        &bonsai_network(),
                        height,
                        &source.selected,
                        &recipient,
                        PaymentAmount::Exact(quote.recipient_value),
                        Some(&Change::Legacy {
                            network: bonsai_network().network_type(),
                            address,
                        }),
                        &fee_rule,
                    )
                    .map_err(|_| invalid())?;
                    if payment.recipient_value != quote.recipient_value
                        || payment.fee != quote.fee
                        || payment.change_value != quote.change_value
                    {
                        return Err(invalid().into());
                    }
                    Ok(payment)
                })
                .map_err(error)?;
            (
                durable,
                payment,
                Some(LegacyChange::Internal(index, quote.change_value)),
            )
        } else {
            let durable = db
                .reserve_pq_transparent_payment(id, &quote.pczt)
                .map_err(error)?;
            (durable, quote, input_change)
        };
    draft.durable = Some(durable_id);
    let (handle, _) = match super::reserve_proposal_inputs(
        &mut db,
        path,
        bonsai_network(),
        vec![], // The SDK owns all public input locks under the durable proposal ID.
        quote.pczt.expiry_height(),
        flow,
    ) {
        Ok(v) => v,
        Err(e) => {
            db.cancel_pq_transparent_payment(durable_id)
                .map_err(error)?;
            return Err(e.into());
        }
    };
    draft.handle = Some(handle);
    let saved = Request {
        state: RequestState::Ready,
        network: bonsai_network(),
        path: path.into(),
        account: id,
        flow: flow.into(),
        durable_id,
        envelope: quote.pczt.serialize(),
        vault,
        funding: std::mem::take(&mut source.funding),
        legacy: source.legacy,
        pq_keys: source.pq_keys,
        change_index,
        legacy_change,
        #[cfg(feature = "bonsai-hardware")]
        shielding: match recipient {
            Destination::Ironwood { address, .. } => Some(ledger::Shielding {
                address: to.to_owned(),
                recipient: address,
                value: quote.recipient_value,
                change: quote.change_value,
                fee: quote.fee,
            }),
            _ => None,
        },
        tex: leg,
    };
    write_conn
        .execute(
            "UPDATE ext_vizor_bonsai_payments SET proposal_id=?2 WHERE proposal_id=?1",
            params![stage, durable_id],
        )
        .map_err(error)?;
    REQUESTS.lock().map_err(error)?.insert(handle, saved);
    draft.committed = true;
    Ok((quote, Some(handle), pq_count))
}

pub(crate) fn quote_vault_max(
    path: &str,
    uuid: &str,
    to: &str,
    pool: &str,
) -> Result<(u64, u64), WalletFailure> {
    let funding = match pool {
        "ironwood" => return shielded::quote_vault_max(path, uuid, to),
        "transparent" => Funding::Legacy,
        "quantum_safe_only" => Funding::Pq,
        _ => return Err("Expected an explicit vault funding pool".into()),
    };
    price(path, uuid, to, None, funding, MaxScope::Vault)
}

/// The amount and the fee of a payment from `funding`, or of the largest one for `None`.
fn price(
    path: &str,
    uuid: &str,
    to: &str,
    amount: Option<u64>,
    funding: Funding,
    max_scope: MaxScope,
) -> Result<(u64, u64), WalletFailure> {
    if let Some(quote) = shield::quote(path, bonsai_network(), uuid, to, amount, funding.into())? {
        return Ok(quote);
    }
    let (q, _, _) = plan(path, uuid, to, amount, None, funding, max_scope)?;
    Ok((q.recipient_value.into_u64(), q.fee.into_u64()))
}

pub(crate) fn quote(
    path: &str,
    uuid: &str,
    to: &str,
    amount: Option<u64>,
) -> Result<(u64, u64), WalletFailure> {
    price(
        path,
        uuid,
        to,
        amount,
        Funding::Automatic,
        MaxScope::Signable,
    )
}
/// Explicit Vault funding: never re-spend the account's Quantum-Safe coins.
pub(crate) fn quote_transparent(
    path: &str,
    uuid: &str,
    to: &str,
    amount: Option<u64>,
) -> Result<(u64, u64), WalletFailure> {
    price(path, uuid, to, amount, Funding::Legacy, MaxScope::Signable)
}
pub(crate) fn quote_pq(
    path: &str,
    uuid: &str,
    to: &str,
    amount: Option<u64>,
) -> Result<(u64, u64), WalletFailure> {
    price(path, uuid, to, amount, Funding::Pq, MaxScope::Signable)
}
/// Quote the same PQ-only inputs as a Vault send without reserving them.
#[cfg(feature = "bonsai-hardware")]
pub(crate) fn quote_pq_coins(
    path: &str,
    uuid: &str,
    to: &str,
    amount: u64,
) -> Result<u32, WalletFailure> {
    let (_, _, count) = plan(
        path,
        uuid,
        to,
        Some(amount),
        None,
        Funding::Pq,
        MaxScope::Signable,
    )?;
    Ok(u32::try_from(count).map_err(error)?)
}

pub(crate) fn propose_pq(
    path: &str,
    uuid: &str,
    to: &str,
    amount: u64,
    flow: &str,
) -> Result<send::ProposalResult, WalletFailure> {
    propose_with_source(path, uuid, to, amount, flow, Funding::Pq)
}
pub(crate) fn propose(
    path: &str,
    uuid: &str,
    to: &str,
    amount: u64,
    flow: &str,
) -> Result<send::ProposalResult, WalletFailure> {
    propose_with_source(path, uuid, to, amount, flow, Funding::Automatic)
}

pub(crate) fn propose_transparent(
    path: &str,
    uuid: &str,
    to: &str,
    amount: u64,
    flow: &str,
) -> Result<send::ProposalResult, WalletFailure> {
    propose_with_source(path, uuid, to, amount, flow, Funding::Legacy)
}

fn propose_with_source(
    path: &str,
    uuid: &str,
    to: &str,
    amount: u64,
    flow: &str,
    funding: Funding,
) -> Result<send::ProposalResult, WalletFailure> {
    with_wallet_db_write_lock("bonsai.propose", || {
        let (network, sources) = (bonsai_network(), funding.into());
        if let Some(proposal) = shield::propose(path, network, uuid, to, amount, flow, sources)? {
            return Ok(proposal);
        }
        let (q, id, _) = plan(
            path,
            uuid,
            to,
            Some(amount),
            Some(flow),
            funding,
            MaxScope::Signable,
        )?;
        Ok(send::ProposalResult {
            proposal_id: id.unwrap(),
            needs_sapling_params: false,
            fee_zatoshi: q.fee.into_u64(),
        })
    })
}
/// The network and account of pending proposal `handle`, or `None` when it is not a
/// Bonsai payment. Reading it claims nothing; see [`claim_execution`].
#[cfg(feature = "bonsai-hardware")]
pub(crate) fn request_context(
    handle: u64,
    flow: &str,
) -> Result<Option<(WalletNetwork, AccountUuid)>, String> {
    let requests = REQUESTS.lock().map_err(error)?;
    match requests.get(&handle) {
        Some(r) if r.flow == flow => Ok(Some((r.network, r.account))),
        Some(_) => Err("Send flow mismatch".into()),
        None => Ok(None),
    }
}

/// Claim before loading secrets. Keep the entry visible to recover_unsigned
/// while the caller awaits RPCs, without holding a mutex during I/O.
pub(super) struct ExecutionClaim {
    handle: u64,
    request: Request,
    on_drop: Option<RequestState>,
}

pub(super) fn claim_execution(
    path: &str,
    handle: u64,
    flow: &str,
) -> Result<Option<ExecutionClaim>, String> {
    claim_in_state(path, handle, flow, RequestState::Ready)
}

fn claim_in_state(
    path: &str,
    handle: u64,
    flow: &str,
    expected: RequestState,
) -> Result<Option<ExecutionClaim>, String> {
    proposal_locks::require_active_session()?;
    let mut requests = REQUESTS.lock().map_err(error)?;
    let Some(r) = requests.get_mut(&handle) else {
        return Ok(None);
    };
    if r.path != path || r.flow != flow {
        return Err("Proposal owner mismatch".into());
    }
    if r.state != expected {
        return Err("Proposal already executing or consumed".into());
    }
    let request = r.clone();
    r.state = RequestState::Executing;
    Ok(Some(ExecutionClaim {
        handle,
        request,
        on_drop: Some(RequestState::DiscardOnly),
    }))
}

/// Whether a failed execution left `handle` ready for another attempt with the
/// same reviewed proposal. `execute_in_context` decides which failures do.
#[cfg(feature = "bonsai-hardware")]
fn reopened(handle: u64) -> bool {
    REQUESTS
        .lock()
        .unwrap_or_else(|e| e.into_inner())
        .get(&handle)
        .is_some_and(|r| r.state == RequestState::Ready)
}

impl Drop for ExecutionClaim {
    fn drop(&mut self) {
        // A cancelled future or an error cannot reopen a signing capability.
        let mut requests = REQUESTS.lock().unwrap_or_else(|e| e.into_inner());
        if let Some(state) = self.on_drop {
            if let Some(r) = requests.get_mut(&self.handle) {
                r.state = state;
            }
        } else {
            requests.remove(&self.handle);
        }
    }
}

// A hardware signer may keep a copy even if the user later cancels. Software
// signing stays local until the SDK commits the signed payment and change together.
fn expose_legacy_change(path: &str, durable_id: Uuid) -> Result<(), String> {
    with_wallet_db_write_lock("bonsai.expose_legacy_change", || {
        proposal_locks::require_active_session()?;
        let mut db = open_wallet_db_for_read(path, bonsai_network())?;
        db.expose_pq_transparent_change(durable_id).map_err(error)
    })
}

pub(crate) fn discard(handle: u64, flow: &str) -> Result<(), String> {
    let (network, path, durable_id) = {
        let mut requests = REQUESTS.lock().map_err(error)?;
        let Some(r) = requests.get_mut(&handle) else {
            return Ok(());
        };
        if r.flow != flow {
            return Err("Send flow mismatch".into());
        }
        // A losing caller must not reach the shared input lock cleanup.
        if r.state == RequestState::Executing {
            return Err("Proposal execution in progress".into());
        }
        r.state = RequestState::DiscardOnly;
        (r.network, r.path.clone(), r.durable_id)
    };
    let _network = crate::wallet::network::enter_pq_network(network);
    let cancelled = with_wallet_db_write_lock("bonsai.cancel", || {
        let mut db = open_wallet_db_for_read(&path, bonsai_network())?;
        let cancelled = db
            .cancel_pq_transparent_payment(durable_id)
            .map_err(error)?;
        if cancelled {
            let conn = open_wallet_raw_conn_with_timeout(&path, READ_DB_BUSY_TIMEOUT)?;
            tex::release(&conn, durable_id)?;
            conn.execute(
                "DELETE FROM ext_vizor_bonsai_payments WHERE proposal_id=?1",
                [durable_id],
            )
            .map_err(error)?;
        }
        Ok::<_, String>(cancelled)
    })?;
    REQUESTS.lock().map_err(error)?.remove(&handle);
    if cancelled {
        super::finish_stored_proposal(handle, flow, true)?;
    }
    Ok(())
}

/// How long a signed payment waits for the app's sync to index a block that
/// landed during its broadcast check, before it is left for rebroadcast.
const BROADCAST_CHECK_WAIT: std::time::Duration = std::time::Duration::from_secs(60);

/// The consensus branch of the block after `tip`, which a payment sent now has to match.
fn next_block_branch(tip: &zcash_client_backend::proto::service::BlockId) -> TransactionBranch {
    let next = BlockHeight::from_u32(tip.height as u32) + 1;
    BranchId::for_height(&bonsai_network(), next).into()
}

/// Returns a signed payment's bytes once its broadcast check passes. That check
/// needs the address index at the live tip, so a block that lands during it fails
/// it. Then this waits for the app's own sync to index the new tip and checks
/// again, until [`BROADCAST_CHECK_WAIT`]. Any other failure returns at once.
async fn checked_for_broadcast(
    path: &str,
    account: AccountUuid,
    proposal: Uuid,
    client: &mut zcash_client_backend::proto::service::compact_tx_streamer_client::CompactTxStreamerClient<tonic::transport::Channel>,
) -> Result<Vec<u8>, String> {
    let deadline = tokio::time::Instant::now() + BROADCAST_CHECK_WAIT;
    loop {
        let before = crate::wallet::sync_engine::get_latest_block(client)
            .await
            .map_err(error)?;
        let failure = match open_wallet_db_for_read(path, bonsai_network())?
            .pq_transparent_payment_for_broadcast_on_branch(
                proposal,
                next_block_branch(&before),
                client,
            )
            .await
        {
            Ok(raw) => {
                crate::wallet::sync_engine::check_broadcast_branch(client, bonsai_network(), &raw)
                    .await
                    .map_err(error)?;
                return Ok(raw);
            }
            Err(e) => error(e),
        };
        let mut live = crate::wallet::sync_engine::get_latest_block(client)
            .await
            .map_err(error)?;
        let tip_unchanged = live == before && require_live_index(path, account, &live).is_ok();
        if tip_unchanged || tokio::time::Instant::now() >= deadline {
            return Err(failure);
        }
        log::info!(
            "Quantum-Safe: tip moved during the broadcast check ({failure}); waiting for sync"
        );
        while require_live_index(path, account, &live).is_err() {
            if tokio::time::Instant::now() >= deadline {
                return Err(failure);
            }
            tokio::time::sleep(std::time::Duration::from_millis(500)).await;
            proposal_locks::require_active_session()?;
            live = crate::wallet::sync_engine::get_latest_block(client)
                .await
                .map_err(error)?;
        }
    }
}

impl ExecutionClaim {
    pub(super) async fn execute(
        self,
        url: &str,
        load_seed: impl FnOnce(WalletNetwork, AccountUuid) -> Result<SecretVec<u8>, String>,
    ) -> Result<send::ExecuteProposalResult, String> {
        let network = self.request.network;
        if self.request.vault.is_some() {
            return Err("Use Vault QR signing for this proposal".into());
        }
        let seed = load_seed(network, self.request.account)?;
        self.authorize(url, move |path, r, db, index, height| {
            software_account(db, r.account)?;
            let seed_fingerprint = verify_seed(db, r.account, &seed)?;
            let mut pczt = Pczt::parse(&r.envelope, &bonsai_network(), height)
                .map_err(|e| format!("Invalid proposal: {e:?}"))?;
            // ZIP 374 signers trust the coins claimed by the PCZT.
            pczt.verify_spent_coins(&r.funding)
                .map_err(|e| format!("Invalid proposal: {e:?}"))?;
            signing_checks::inputs(path, r, &pczt)?;
            signing_checks::legacy_change(db, r, &pczt)?;
            let mut signer = SeedPqSigner::new(&seed, &bonsai_network(), height).map_err(error)?;
            signing_checks::change(r, &pczt, &mut signer, &seed_fingerprint, index, height)?;
            let usk = UnifiedSpendingKey::from_seed(&bonsai_network(), seed.expose_secret(), index)
                .map_err(error)?;
            pczt.finalize_io()
                .map_err(|e| format!("Finalize Ironwood inputs: {e:?}"))?;
            pczt.prove(super::pczt::ironwood_orchard_proving_key())
                .map_err(|e| format!("Ironwood proof failed: {e:?}"))?;
            let ask = orchard::keys::SpendAuthorizingKey::from(usk.orchard());
            pczt.sign_ironwood(&ask)
                .map_err(|e| format!("Ironwood signing failed: {e:?}"))?;
            for (i, (scope, index)) in r.legacy.iter().enumerate() {
                let sk = usk
                    .transparent()
                    .derive_secret_key(*scope, *index)
                    .map_err(error)?;
                pczt.sign_legacy(i, &sk)
                    .map_err(|e| format!("Transparent signing failed: {e:?}"))?;
            }
            pczt.sign_bonsai(|request| {
                let key = r
                    .pq_keys
                    .iter()
                    .find(|k| k.public_key == *request.public_key())
                    .ok_or(zakura_pq_keys::PqSignerError::InvalidRange)?;
                let sig = signer.sign(&[PqSignRequest {
                    origin: key.origin,
                    message: request.digest().to_vec(),
                    ctx: request.signing_context().into(),
                }])?;
                Ok::<_, zakura_pq_keys::PqSignerError>(Some(sig.into_iter().next().unwrap().0))
            })
            .map_err(|e| format!("Quantum-Safe signing failed: {e:?}"))?;
            let payment = match &r.tex {
                Some(leg) => {
                    let funding = tex::funding(&pczt.serialize(), height)?;
                    let mut db = open_wallet_db_for_read(path, bonsai_network())?;
                    let b = tex::payment_pczt(&mut db, r.account, leg, &funding, height)?;
                    Some(tex::sign(b, &usk, leg)?)
                }
                None => None,
            };
            Ok((pczt.serialize(), payment))
        })
        .await
    }

    async fn authorize(
        mut self,
        url: &str,
        sign: impl FnOnce(
            &str,
            &Request,
            &WalletDatabase,
            zip32::AccountId,
            BlockHeight,
        ) -> Result<Signed, String>,
    ) -> Result<send::ExecuteProposalResult, String> {
        self.authorize_with_channel(url, BroadcastChannel::Reuse, sign)
            .await
    }

    async fn authorize_with_channel(
        &mut self,
        url: &str,
        channel: BroadcastChannel,
        sign: impl FnOnce(
            &str,
            &Request,
            &WalletDatabase,
            zip32::AccountId,
            BlockHeight,
        ) -> Result<Signed, String>,
    ) -> Result<send::ExecuteProposalResult, String> {
        let network = self.request.network;
        proposal_locks::require_active_session()?;
        let result = crate::wallet::network::in_pq_network(
            network,
            execute_in_context(
                url,
                self.handle,
                &self.request,
                channel,
                sign,
                &mut self.on_drop,
            ),
        )
        .await;
        if result.is_ok() {
            self.on_drop = None;
        }
        result
    }
}

#[cfg(test)]
async fn execute(
    path: &str,
    url: &str,
    handle: u64,
    flow: &str,
    seed: SecretVec<u8>,
) -> Result<send::ExecuteProposalResult, String> {
    claim_execution(path, handle, flow)?
        .ok_or("Proposal not found")?
        .execute(url, |_, _| Ok(seed))
        .await
}

/// Receives a Ledger payment's progress, from the thread that signs it.
#[cfg(feature = "bonsai-hardware")]
pub(crate) type LedgerProgress =
    Box<dyn Fn(crate::wallet::ledger::bonsai::PaymentProgress) + Send + Sync>;

/// Signs a Ledger account's reviewed payment on the device, then stores and
/// broadcasts it like [`execute`], reporting how far it has got to `progress`.
#[cfg(feature = "bonsai-hardware")]
pub(crate) async fn execute_ledger(
    path: &str,
    url: &str,
    handle: u64,
    flow: &str,
    app_version: String,
    progress: LedgerProgress,
) -> Result<send::ExecuteProposalResult, String> {
    claim_execution(path, handle, flow)?
        .ok_or("Proposal not found")?
        .authorize_with_channel(
            url,
            BroadcastChannel::Reconnect,
            move |path, r, db, _, height| {
                if ledger::account_index(db, r.account)?.is_none() {
                    return Err("This account is not a Ledger account".into());
                }
                let mut pczt = Pczt::parse(&r.envelope, &bonsai_network(), height)
                    .map_err(|e| format!("Invalid proposal: {e:?}"))?;
                signing_checks::inputs(path, r, &pczt)?;
                let payment = r.tex.as_ref().map(|leg| {
                    move |a: &Pczt| {
                        let a = tex::funding(&a.serialize(), height)?;
                        tex::payment_bytes(path, r.account, leg, &a, height)
                    }
                });
                let payment = payment
                    .as_ref()
                    .map(|p| p as &crate::wallet::ledger::bonsai::SecondLeg);
                let signed = ledger::sign(path, r, &mut pczt, &app_version, payment, &progress)?;
                Ok((
                    pczt.serialize(),
                    signed.map(tex::signed_payment).transpose()?,
                ))
            },
        )
        .await
}

/// The Quantum-Safe coins a Ledger signs for proposal `handle` of `flow`, or
/// `None` when it is not a pending Bonsai payment.
#[cfg(feature = "bonsai-hardware")]
pub(crate) fn pq_coins(handle: u64, flow: &str) -> Option<usize> {
    let requests = REQUESTS.lock().ok()?;
    let r = requests.get(&handle)?;
    (r.flow == flow).then_some(r.pq_keys.len())
}

/// A signed payment's leg A PCZT, and for a TEX payment its signed leg B.
type Signed = (Vec<u8>, Option<Vec<u8>>);

enum BroadcastChannel {
    Reuse,
    #[cfg(feature = "bonsai-hardware")]
    Reconnect,
}

/// Records the stored transaction `txid`, which moves Quantum-Safe coins, and transparent ones
/// if `mixed`, to the account's own shielded address `to`. Activity and Home show it as a
/// withdrawal while it is pending. The wallet library has no reservation for it.
pub(super) fn record_withdrawal(
    path: &str,
    account: AccountUuid,
    to: &str,
    amount: u64,
    fee: u64,
    mixed: bool,
    txid: &zcash_protocol::TxId,
) -> Result<(), String> {
    with_wallet_db_write_lock("bonsai.record_withdrawal", || {
        schema(path)?;
        let source = if mixed { "mixed" } else { "quantum_safe" };
        open_wallet_raw_conn_with_timeout(path, READ_DB_BUSY_TIMEOUT)?
            .execute(
                "INSERT INTO ext_vizor_bonsai_payments(proposal_id,account_uuid,address,value,fee,
                     txid,owner_process,source_pool,recipient_owned,recipient_pool,expiry_height)
                 SELECT ?1,?2,?3,?4,?5,?6,?7,?8,1,'ironwood',expiry_height
                 FROM transactions WHERE txid=?9",
                params![
                    Uuid::new_v4(),
                    account.expose_uuid(),
                    to,
                    amount,
                    fee,
                    hex::encode(txid.as_ref()),
                    PROCESS.as_str(),
                    source,
                    txid.as_ref()
                ],
            )
            .map_err(error)?;
        Ok(())
    })
}

fn mark_submitted(conn: &rusqlite::Connection, proposal: Uuid) -> Result<(), String> {
    conn.execute(
        "UPDATE ext_vizor_bonsai_payments SET submitted=1 WHERE proposal_id=?1 AND submitted=0",
        [proposal],
    )
    .map_err(error)?;
    Ok(())
}

async fn signing_payment_target(
    url: &str,
    wallet_network: WalletNetwork,
) -> Result<zcash_client_backend::proto::PaymentTarget, WalletFailure> {
    // The QR leaves the wallet before finish can check the signed reply.
    let mut client = crate::wallet::sync_engine::open_isolated_lwd_channel(url)
        .await
        .map_err(|e| WalletFailure::coded(FailureCode::RetryAfterRecovery, error(e)))?;
    let payment = crate::wallet::sync_engine::fresh_payment_target(&mut client, wallet_network)
        .await
        .map_err(|e| WalletFailure::coded(FailureCode::RetryAfterRecovery, error(e)))?;
    payment
        .require_device_support()
        .map_err(|e| WalletFailure::coded(FailureCode::PaymentBranchChanged, error(e)))?;
    Ok(payment)
}

// A reviewed envelope cannot be rewritten if the live branch or expiry window changed.
fn check_reviewed_payment(
    reviewed: &Pczt,
    payment: &zcash_client_backend::proto::PaymentTarget,
) -> Result<(), WalletFailure> {
    check_payment_window(
        reviewed.transaction_branch(),
        reviewed.expiry_height(),
        payment,
    )
}

fn check_payment_window(
    branch: zcash_primitives::transaction::TransactionBranch,
    signed_expiry: BlockHeight,
    payment: &zcash_client_backend::proto::PaymentTarget,
) -> Result<(), WalletFailure> {
    if branch != payment.branch() {
        return Err(WalletFailure::coded(
            FailureCode::PaymentBranchChanged,
            "Payment branch changed. Review a new payment.",
        ));
    }
    let expiry = payment
        .checked_expiry(signed_expiry)
        .map_err(|e| WalletFailure::coded(FailureCode::PaymentExpired, error(e)))?;
    if expiry != signed_expiry {
        return Err(WalletFailure::coded(
            FailureCode::PaymentExpired,
            "The payment expiry changed. Review a new payment.",
        ));
    }
    Ok(())
}

async fn execute_in_context(
    url: &str,
    handle: u64,
    r: &Request,
    channel: BroadcastChannel,
    sign: impl FnOnce(
        &str,
        &Request,
        &WalletDatabase,
        zip32::AccountId,
        BlockHeight,
    ) -> Result<Signed, String>,
    on_drop: &mut Option<RequestState>,
) -> Result<send::ExecuteProposalResult, String> {
    let path = r.path.as_str();
    let total_count = 1 + u32::from(r.tex.is_some());
    let connected = async {
        // Like other sends, a payment's check and broadcast use their own Tor circuit.
        let mut client = crate::wallet::sync_engine::open_isolated_lwd_channel(url)
            .await
            .map_err(error)?;
        zcash_client_backend::pq_transparent::history::check_index(
            &mut client,
            bonsai_network().network_type(),
        )
        .await
        .map_err(error)?;
        let payment = crate::wallet::sync_engine::fresh_payment_target(&mut client, r.network)
            .await
            .map_err(error)?;
        Ok::<_, String>((client, payment))
    }
    .await;
    // Nothing is stored or sent yet, so a Keystone's signature stays usable.
    // A Vault request reopens in its own signing state, like the tip races below.
    let (mut client, payment) = connected.inspect_err(|_| *on_drop = Some(r.state))?;
    let live = payment.tip().clone();
    // Keep the chain-parameter context on this thread. Tokio lends its worker
    // to another thread while this CPU-heavy proof/signing section is running.
    let (raw, txids, receipt) = tokio::task::block_in_place(move || {
        let _network = crate::wallet::network::enter_pq_network(r.network);
        let flow = r.flow.as_str();
        let db = open_wallet_db_for_read(path, bonsai_network())?;
        let index = if r.vault.is_some() {
            let vault = vault::require_vault(path, r.network, r.account)?;
            zip32::AccountId::try_from(vault.export.account_index())
                .map_err(|_| "Invalid Vault account index")?
        } else {
            account(&db, r.account)?
        };
        let height = target(&db)?;
        // Besides a failed connection, only a pre-signing tip race may
        // reuse this reviewed proposal.
        if let Err(e) = require_live_index(path, r.account, &live) {
            if matches!(e.as_str(), SYNC_REQUIRED | TIP_MISMATCH) {
                *on_drop = Some(r.state);
            }
            return Err(e);
        }
        if live.height.checked_add(1) != Some(u64::from(u32::from(height))) {
            *on_drop = Some(r.state);
            return Err(SYNC_REQUIRED.into());
        }
        // The durable request was already reviewed. A new ID or a shorter
        // expiry needs a new quote, never a rewrite of its signing bytes.
        let reviewed =
            Pczt::parse(&r.envelope, &r.network, height).map_err(|_| "Invalid reviewed payment")?;
        check_reviewed_payment(&reviewed, &payment)?;
        let branch = payment.branch();
        let (signed_pczt, payment) = sign(path, r, &db, index, height)?;
        with_wallet_db_write_lock("bonsai.store_signed", || {
            proposal_locks::require_active_session()?;
            let mut db = open_wallet_db_for_read(path, bonsai_network())?;
            if r.vault.is_some() {
                vault::checked_request(r)?;
            } else {
                account(&db, r.account)?;
            }
            let lock = super::stored_proposal_lock(handle, flow)?;
            if !lock.inputs.is_empty() {
                proposal_locks::mark_retain_until_expiry(path, lock.owner)?;
            }
            // Store leg B before leg A counts as signed, so a signed leg A always has it.
            let payment_txid = if let Some(b) = &payment {
                let txid =
                    Transaction::read(b.as_slice(), zcash_protocol::consensus::BranchId::Nu8)
                        .map_err(error)?
                        .txid();
                open_wallet_raw_conn_with_timeout(path, READ_DB_BUSY_TIMEOUT)?
                    .execute(
                        "UPDATE ext_vizor_bonsai_payments SET payment_tx=?2,payment_txid=?3 WHERE proposal_id=?1",
                        params![r.durable_id, b, hex::encode(txid.as_ref())],
                    )
                    .map_err(error)?;
                Some(txid)
            } else {
                None
            };
            db.store_signed_pq_transparent_payment_on_branch(
                r.durable_id,
                branch,
                &signed_pczt,
                &r.funding,
            )
            .map_err(error)?;
            // Extraction creates a binding signature. Always use the first bytes
            // committed by the SDK, including on this initial network attempt.
            let conn = open_wallet_raw_conn_with_timeout(path, READ_DB_BUSY_TIMEOUT)?;
            let raw: Vec<u8> = conn
                .query_row(
                    "SELECT signed_tx FROM pq_transparent_proposals WHERE id=?1",
                    [r.durable_id],
                    |row| row.get(0),
                )
                .map_err(error)?;
            let signed =
                Transaction::read(raw.as_slice(), zcash_protocol::consensus::BranchId::Nu8)
                    .map_err(error)?;
            // The IDs describe the stored signatures even when neither transaction
            // has reached the network. Only the broadcast count tracks acceptance.
            let txids = match payment_txid {
                Some(b) => format!("{},{}", signed.txid(), b),
                None => signed.txid().to_string(),
            };
            // Once signed, a metadata failure must leave the payment pending.
            let receipt = conn.execute(
                "UPDATE ext_vizor_bonsai_payments SET txid=?2,last_attempt=unixepoch() WHERE proposal_id=?1",
                params![r.durable_id, hex::encode(signed.txid().as_ref())],
            );
            Ok::<_, String>((raw, txids, receipt))
        })
    })?;
    // Ledger signing can leave the preflight connection idle for several minutes.
    // A connection failure here must leave the saved payment pending, just like a
    // failed tip check. Never ask the device to sign again to retry submission.
    let check = async {
        receipt.map_err(error)?;
        match channel {
            BroadcastChannel::Reuse => {}
            #[cfg(feature = "bonsai-hardware")]
            BroadcastChannel::Reconnect => {
                client = crate::wallet::sync_engine::open_isolated_lwd_channel(url)
                    .await
                    .map_err(error)?;
            }
        }
        checked_for_broadcast(path, r.account, r.durable_id, &mut client).await
    }
    .await;
    if let Err(e) = check {
        return Ok(send::ExecuteProposalResult {
            txids,
            status: "pending_broadcast".into(),
            broadcasted_count: 0,
            total_count,
            message: Some(e),
            notices: vec![],
            broadcast_failure_kind: Some("unknown".into()),
            frozen_pool: None,
        });
    }
    // Recheck session/account after signing and before the first network submission.
    proposal_locks::require_active_session()?;
    if r.vault.is_some() {
        vault::checked_request(r)?;
    } else {
        account(&open_wallet_db_for_read(path, bonsai_network())?, r.account)?;
    }
    let response =
        crate::wallet::sync_engine::send_transaction_with_status(&mut client, &raw).await;
    // As for legacy sends, the kind says whether the server rejected this attempt or it failed in
    // transit. Either way the payment stays pending and is rebroadcast until it expires.
    let (mut message, mut failure_kind) = match response {
        Ok(resp) => match super::broadcast::send_response_rejection_error(&resp) {
            Some(rejection) => (Some(rejection), Some("rejected")),
            None => (None, None),
        },
        Err(e) => (Some(e.to_string()), Some("unknown")),
    };
    if let Some(message) = &message {
        log::warn!("Quantum-Safe: first broadcast failed: {message}");
    } else if let Err(e) = with_wallet_db_write_lock("bonsai.mark_submitted", || {
        let conn = open_wallet_raw_conn_with_timeout(path, READ_DB_BUSY_TIMEOUT)?;
        mark_submitted(&conn, r.durable_id)
    }) {
        // A local bookkeeping failure must not turn a successful send into a retry.
        log::warn!("Quantum-Safe: failed to record submission: {e}");
    }
    let mut broadcasted_count = u32::from(message.is_none());
    if r.tex.is_some() && message.is_none() {
        // The server holds A now, so failing here would report a sent payment as failed.
        // Refresh hands off B once it sees A without this marker.
        if let Err(e) =
            open_wallet_raw_conn_with_timeout(path, READ_DB_BUSY_TIMEOUT).and_then(|c| {
                c.execute(
                    "UPDATE ext_vizor_bonsai_payments SET submitted=1 WHERE proposal_id=?1",
                    [r.durable_id],
                )
                .map_err(error)
            })
        {
            log::warn!("Quantum-Safe: TEX payment not marked submitted: {e}");
        }
        // A failure here leaves leg B to the next refresh; see `tex::hand_off_pending`.
        match tex::hand_off(path, Some(&mut client), r.durable_id).await {
            Ok(None) => broadcasted_count += 1,
            Ok(Some(e)) | Err(e) => (message, failure_kind) = (Some(e), Some("unknown")),
        }
    }
    Ok(send::ExecuteProposalResult {
        txids,
        status: if broadcasted_count == total_count {
            "broadcasted"
        } else if broadcasted_count > 0 {
            "partial_broadcast"
        } else {
            "pending_broadcast"
        }
        .into(),
        broadcasted_count,
        total_count,
        frozen_pool: message
            .as_deref()
            .and_then(super::broadcast::frozen_pool)
            .map(str::to_owned),
        message,
        notices: vec![],
        broadcast_failure_kind: failure_kind.map(str::to_owned),
    })
}

#[cfg(test)]
mod tests;
