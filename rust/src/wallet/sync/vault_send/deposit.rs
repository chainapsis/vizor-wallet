//! Durable Vault swap and Pay deposits.
//!
//! A deposit is checkpointed the way a Ledger signed operation is. On the
//! final Vault response, one SQLite transaction inserts an attempt row
//! that links the prepared transaction to its swap intent, and transfers the
//! proposal's process-scoped reservation to that attempt with
//! [`proposal_locks::checkpoint_owner`], retained until expiry. From then on
//! Rust alone decides whether the deposit may be signed again
//! ([`attempt`]). Acknowledgment retains the result. The row closes only
//! on proven expiry or when submission fails
//! before anything reached a node ([`close_unsent`]). A failure Rust marks
//! retryable keeps it open, for the same signatures to be sent again.

use rusqlite::{params, Connection, OptionalExtension, TransactionBehavior};
use zcash_client_backend::wallet::LockOwner;
use zcash_primitives::{block::BlockHash, transaction::TxId};

use super::super::{
    broadcast_notice::{self, BroadcastNotice},
    proposal_locks, StoreAndBroadcastPcztsResult,
};
use crate::wallet::{
    db::{open_wallet_raw_conn_with_timeout, with_wallet_db_write_lock, WALLET_DB_BUSY_TIMEOUT},
    network::WalletNetwork,
};

const TABLE: &str = "vizor_vault_deposit_attempts";
/// Checkpointed; the broadcast may or may not have reached the network.
const STATE_SUBMITTING: &str = "submitting";
/// A broadcast result the swap intent has not recorded yet.
const STATE_RESULT: &str = "result";
/// The intent recorded the result. Keep guarding the order against a second deposit.
const STATE_RECORDED: &str = "recorded";

/// What a restored swap intent may do with its Vault deposit.
#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) enum Attempt {
    /// No open attempt: the deposit may be signed.
    Closed,
    /// The deposit may be on the network and is not settled yet.
    Pending { txid: String },
    /// A broadcast result to record on the intent, then [`acknowledge`].
    Result(DepositResult),
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) struct DepositResult {
    pub txid: String,
    pub status: String,
    pub message: Option<String>,
    pub notices: Vec<BroadcastNotice>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
struct Row {
    operation_id: String,
    txids: Vec<String>,
    expiry_height: u32,
    state: String,
    status: Option<String>,
    message: Option<String>,
    notices: Option<String>,
}

fn network_name(network: WalletNetwork) -> &'static str {
    match network {
        WalletNetwork::Main => "main",
        WalletNetwork::Test => "test",
        WalletNetwork::Regtest => "regtest",
    }
}

fn operation_id(intent_id: &str) -> String {
    format!("vault_deposit:{intent_id}")
}

fn ensure_table(conn: &Connection) -> Result<(), String> {
    const DEFINITION: &str = "(
            network TEXT NOT NULL,
            intent_id TEXT NOT NULL,
            account_uuid TEXT NOT NULL,
            operation_id TEXT NOT NULL,
            txids TEXT NOT NULL,
            expiry_height INTEGER NOT NULL,
            state TEXT NOT NULL CHECK(state IN ('submitting', 'result', 'recorded')),
            status TEXT,
            message TEXT,
            notices TEXT,
            PRIMARY KEY (network, intent_id)
        )";
    conn.execute_batch(&format!("CREATE TABLE IF NOT EXISTS {TABLE} {DEFINITION}"))
        .map_err(|e| format!("Initialize Vault deposit attempts: {e}"))?;
    let schema: String = conn
        .query_row(
            "SELECT sql FROM sqlite_master WHERE type = 'table' AND name = ?1",
            [TABLE],
            |row| row.get(0),
        )
        .map_err(|e| format!("Read Vault deposit schema: {e}"))?;
    if schema.contains("'recorded'") {
        return Ok(());
    }

    // SQLite cannot widen a CHECK in place. Keep every in-flight deposit
    // guarded even if copying the rows or replacing the table fails.
    const COLUMNS: &str = "network, intent_id, account_uuid, operation_id, txids,
                          expiry_height, state, status, message, notices";
    let tx = conn
        .unchecked_transaction()
        .map_err(|e| format!("Begin Vault deposit migration: {e}"))?;
    tx.execute_batch(&format!(
        "CREATE TABLE {TABLE}_upgrade {DEFINITION};
         INSERT INTO {TABLE}_upgrade ({COLUMNS}) SELECT {COLUMNS} FROM {TABLE};
         DROP TABLE {TABLE};
         ALTER TABLE {TABLE}_upgrade RENAME TO {TABLE};"
    ))
    .map_err(|e| format!("Migrate Vault deposit states: {e}"))?;
    tx.commit()
        .map_err(|e| format!("Commit Vault deposit migration: {e}"))
}

/// Records the deposit's prepared transaction for `intent_id` and transfers
/// `owner`'s reservation to the attempt, retained until expiry, in one SQLite
/// transaction. Called before every broadcast attempt: a retry of the same
/// signed deposit finds its own attempt open and keeps it; any other open
/// attempt for the intent is refused.
///
/// A deposit is one transaction with an expiry height. Its broadcast then
/// fails only before the transaction reaches a node: no TEX first round and
/// no expiry-less rejection, which fail after a node saw them.
pub(crate) fn checkpoint(
    db_path: &str,
    network: WalletNetwork,
    account_uuid: &str,
    intent_id: &str,
    owner: LockOwner,
    prepared: &[(TxId, u32)],
) -> Result<(), String> {
    if intent_id.trim().is_empty() {
        return Err("A Vault deposit needs its swap intent".into());
    }
    let (txid, expiry_height) = match prepared {
        [(txid, expiry)] if *expiry != 0 => (txid.to_string(), *expiry),
        _ => return Err("A Vault deposit is one transaction with an expiry height".into()),
    };
    let operation_id = operation_id(intent_id);
    with_wallet_db_write_lock("vault_deposit.checkpoint", || {
        proposal_locks::require_active_session()?;
        let mut connection = open_wallet_raw_conn_with_timeout(db_path, WALLET_DB_BUSY_TIMEOUT)?;
        ensure_table(&connection)?;
        proposal_locks::ensure_schema(&connection)?;
        let tx = connection
            .transaction()
            .map_err(|e| format!("Begin Vault deposit checkpoint: {e}"))?;
        if let Some(row) = load(&tx, network, intent_id)? {
            let account: String = tx
                .query_row(
                    &format!(
                        "SELECT account_uuid FROM {TABLE} WHERE network = ?1 AND intent_id = ?2"
                    ),
                    params![network_name(network), intent_id],
                    |row| row.get(0),
                )
                .map_err(|e| format!("Read Vault deposit attempt: {e}"))?;
            let resent = row.state == STATE_SUBMITTING
                && row.txids == [txid.clone()]
                && row.expiry_height == expiry_height
                && account == account_uuid
                && proposal_locks::holds_operation(&tx, owner, &operation_id)?;
            return if resent {
                Ok(())
            } else {
                Err("This swap already has an open Vault deposit".into())
            };
        }
        tx.execute(
            &format!(
                "INSERT INTO {TABLE} (network, intent_id, account_uuid, operation_id, txids,
                    expiry_height, state)
                 VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7)"
            ),
            params![
                network_name(network),
                intent_id,
                account_uuid,
                operation_id,
                txid,
                expiry_height,
                STATE_SUBMITTING,
            ],
        )
        .map_err(|e| format!("This swap already has an open Vault deposit: {e}"))?;
        proposal_locks::checkpoint_owner(&tx, owner, &operation_id)?;
        tx.commit()
            .map_err(|e| format!("Commit Vault deposit checkpoint: {e}"))
    })
}

/// Records the broadcast result for the intent to pick up. An `expired`
/// result was refused before submission, so it closes the attempt and
/// releases its reservation instead.
pub(crate) fn record_result(
    db_path: &str,
    network: WalletNetwork,
    intent_id: &str,
    prepared_txid: &str,
    result: &StoreAndBroadcastPcztsResult,
) -> Result<bool, String> {
    let notices = broadcast_notice::notices_to_json(&result.notices)?;
    with_wallet_db_write_lock("vault_deposit.record_result", || {
        let mut conn = open_wallet_raw_conn_with_timeout(db_path, WALLET_DB_BUSY_TIMEOUT)?;
        ensure_table(&conn)?;
        let tx = conn.transaction().map_err(|e| e.to_string())?;
        let Some(row) = load(&tx, network, intent_id)? else {
            return Ok(false);
        };
        // Successful local storage releases the proposal lock before this
        // callback runs. The prepared transaction identifies this attempt
        // even after that lock has gone away.
        if row.state != STATE_SUBMITTING || row.txids != [prepared_txid] {
            return Ok(false);
        }
        if !result.txids.is_empty() && result.txids != prepared_txid {
            return Err("Vault deposit result transaction changed".into());
        }
        if result.status == StoreAndBroadcastPcztsResult::EXPIRED {
            tx.execute(
                &format!("DELETE FROM {TABLE} WHERE network = ?1 AND intent_id = ?2"),
                params![network_name(network), intent_id],
            )
            .map_err(|e| format!("Close expired Vault deposit: {e}"))?;
            proposal_locks::release_operation(&tx, &row.operation_id)?;
        } else {
            set_result(
                &tx,
                network,
                intent_id,
                &result.txids,
                &result.status,
                result.message.as_deref(),
                notices.as_deref(),
                Some(&row),
            )?;
        }
        tx.commit()
            .map_err(|e| format!("Commit Vault deposit result: {e}"))?;
        Ok(true)
    })
}

/// `txids` empty keeps the row's own; `checked` set requires the row to
/// still be that attempt.
fn set_result(
    conn: &Connection,
    network: WalletNetwork,
    intent_id: &str,
    txids: &str,
    status: &str,
    message: Option<&str>,
    notices: Option<&str>,
    checked: Option<&Row>,
) -> Result<(), String> {
    if let Some(checked) = checked {
        if load(conn, network, intent_id)?.as_ref() != Some(checked) {
            return Err("The Vault deposit attempt changed while it was settled".into());
        }
    }
    let updated = conn
        .execute(
            &format!(
                "UPDATE {TABLE}
                 SET state = ?3, txids = CASE WHEN ?4 = '' THEN txids ELSE ?4 END,
                     status = ?5, message = ?6, notices = ?7
                 WHERE network = ?1 AND intent_id = ?2 AND state = ?8"
            ),
            params![
                network_name(network),
                intent_id,
                STATE_RESULT,
                txids,
                status,
                message,
                notices,
                STATE_SUBMITTING,
            ],
        )
        .map_err(|e| format!("Record Vault deposit result: {e}"))?;
    if updated != 1 {
        return Err("The Vault deposit attempt changed while its result was recorded".into());
    }
    Ok(())
}

/// Closes the attempt `owner` holds after its broadcast failed before the
/// transaction reached a node, and releases its reservation in the same
/// transaction. Returns false, closing nothing, when `owner` holds no open
/// attempt for the intent: its checkpoint never committed, or the attempt
/// belongs to another payment. The caller keeps the attempt instead for a
/// failure marked retryable.
pub(crate) fn close_unsent(
    db_path: &str,
    network: WalletNetwork,
    intent_id: &str,
    owner: LockOwner,
) -> Result<bool, String> {
    close(
        db_path,
        network,
        intent_id,
        &[STATE_SUBMITTING],
        Some(owner),
    )
}

/// Marks the result recorded without reopening the order. Its reservation
/// is released only when a Ledger acknowledgment would release it: a
/// broadcast whose wallet storage failed keeps its inputs until expiry or
/// until sync reconciles the spend.
pub(crate) fn acknowledge(
    db_path: &str,
    network: WalletNetwork,
    intent_id: &str,
    expected_txid: &str,
) -> Result<(), String> {
    let released = with_wallet_db_write_lock("vault_deposit.acknowledge", || {
        let mut connection = open_wallet_raw_conn_with_timeout(db_path, WALLET_DB_BUSY_TIMEOUT)?;
        ensure_table(&connection)?;
        proposal_locks::ensure_schema(&connection)?;
        let tx = connection.transaction().map_err(|e| e.to_string())?;
        let Some(row) = load(&tx, network, intent_id)? else {
            return Ok(false);
        };
        if row.txids.first().map(String::as_str) != Some(expected_txid) {
            return Err("The Vault deposit attempt changed before acknowledgment".into());
        }
        if row.state == STATE_RECORDED {
            return Ok(false);
        }
        if row.state != STATE_RESULT {
            return Err(format!(
                "The Vault deposit attempt is {}, with no result to acknowledge",
                row.state
            ));
        }
        tx.execute(
            &format!("UPDATE {TABLE} SET state = ?3 WHERE network = ?1 AND intent_id = ?2"),
            params![network_name(network), intent_id, STATE_RECORDED],
        )
        .map_err(|e| format!("Acknowledge Vault deposit: {e}"))?;
        let release = crate::wallet::ledger::acknowledgment_releases_reservation(
            row.status.as_deref(),
            row.message.as_deref(),
            &broadcast_notice::notices_from_json(row.notices.as_deref()),
        );
        if release {
            proposal_locks::release_operation(&tx, &row.operation_id)?;
        }
        tx.commit()
            .map_err(|e| format!("Commit Vault deposit acknowledgment: {e}"))?;
        Ok::<_, String>(release)
    })?;
    if released {
        // The release is durable; startup recovery finishes it if this fails.
        if let Err(error) = proposal_locks::recover_before_balance(db_path, network) {
            log::warn!("Vault deposit reservation cleanup pending: {error}");
        }
    }
    Ok(())
}

/// Deletes the attempt in `states` and, in the same transaction, releases any
/// reservation it still holds, as an acknowledged Ledger operation does.
/// With `owner`, only an attempt whose reservation `owner` holds closes.
fn close(
    db_path: &str,
    network: WalletNetwork,
    intent_id: &str,
    states: &[&str],
    owner: Option<LockOwner>,
) -> Result<bool, String> {
    let closed = with_wallet_db_write_lock("vault_deposit.close", || {
        let mut connection = open_wallet_raw_conn_with_timeout(db_path, WALLET_DB_BUSY_TIMEOUT)?;
        ensure_table(&connection)?;
        proposal_locks::ensure_schema(&connection)?;
        let tx = connection.transaction().map_err(|e| e.to_string())?;
        let Some(row) = load(&tx, network, intent_id)? else {
            return Ok(false);
        };
        if let Some(owner) = owner {
            if !states.contains(&row.state.as_str())
                || !proposal_locks::holds_operation(&tx, owner, &row.operation_id)?
            {
                return Ok(false);
            }
        }
        if !states.contains(&row.state.as_str()) {
            return Err(format!(
                "The Vault deposit attempt is {}, not closable here",
                row.state
            ));
        }
        tx.execute(
            &format!("DELETE FROM {TABLE} WHERE network = ?1 AND intent_id = ?2"),
            params![network_name(network), intent_id],
        )
        .map_err(|e| format!("Close Vault deposit attempt: {e}"))?;
        proposal_locks::release_operation(&tx, &row.operation_id)?;
        tx.commit()
            .map_err(|e| format!("Commit Vault deposit close: {e}"))?;
        Ok(true)
    })?;
    if closed {
        // The release is durable; startup recovery finishes it if this fails.
        if let Err(error) = proposal_locks::recover_before_balance(db_path, network) {
            log::warn!("Vault deposit reservation cleanup pending: {error}");
        }
    }
    Ok(closed)
}

fn load(conn: &Connection, network: WalletNetwork, intent_id: &str) -> Result<Option<Row>, String> {
    conn.query_row(
        &format!(
            "SELECT operation_id, txids, expiry_height, state, status, message, notices
             FROM {TABLE} WHERE network = ?1 AND intent_id = ?2"
        ),
        params![network_name(network), intent_id],
        |row| {
            let txids: String = row.get(1)?;
            Ok(Row {
                operation_id: row.get(0)?,
                txids: txids
                    .split(',')
                    .map(str::trim)
                    .filter(|txid| !txid.is_empty())
                    .map(str::to_string)
                    .collect(),
                expiry_height: row.get(2)?,
                state: row.get(3)?,
                status: row.get(4)?,
                message: row.get(5)?,
                notices: row.get(6)?,
            })
        },
    )
    .optional()
    .map_err(|e| format!("Read Vault deposit attempt: {e}"))
}

pub(crate) fn delete_for_account_with_tx(
    tx: &rusqlite::Transaction<'_>,
    network: WalletNetwork,
    account_uuid: &str,
) -> Result<usize, String> {
    let exists: bool = tx
        .query_row(
            "SELECT EXISTS(SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = ?1)",
            [TABLE],
            |row| row.get(0),
        )
        .map_err(|e| format!("Check Vault deposit attempts: {e}"))?;
    if !exists {
        return Ok(0);
    }
    tx.execute(
        &format!("DELETE FROM {TABLE} WHERE network = ?1 AND account_uuid = ?2"),
        params![network_name(network), account_uuid],
    )
    .map_err(|e| format!("Delete Vault deposit attempts for account: {e}"))
}

/// How an open attempt settles, decided from the wallet and the chain.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Settlement {
    Mined,
    /// Expired on the current chain, as proved by this scanned block.
    Expired {
        scanned: (u32, BlockHash),
    },
    Pending,
}

/// Decides a submitted attempt. The read order is what makes `Expired` safe:
///
/// 1. The fully scanned block first. Sync stores a block's transactions in
///    the same database write that advances the scan, so a later mined read
///    sees every transaction mined at or below that block. Read the other way
///    round, a sync step between the reads could scan past the expiry after
///    the mined read missed the deposit.
/// 2. Whether the wallet holds the deposit mined.
/// 3. Only then the same-fork check migration stop uses: the scanned block's
///    hash must be the current chain's at that height, which commits to every
///    block below it. After a reorganization the wallet has not synced, the
///    deposit may be mined on a branch the scan never saw; checking last also
///    catches one during the reads.
///
/// A height-zero expiry never expires.
async fn settle(
    expiry_height: u32,
    read_scanned: impl FnOnce() -> Result<Option<(u32, BlockHash)>, String>,
    read_mined: impl FnOnce() -> Result<bool, String>,
    chain_hash: impl AsyncFnOnce(u32) -> Result<BlockHash, String>,
) -> Result<Settlement, String> {
    let scanned = read_scanned()?;
    if read_mined()? {
        return Ok(Settlement::Mined);
    }
    let Some((height, hash)) = scanned else {
        return Ok(Settlement::Pending);
    };
    if expiry_height == 0 || height < expiry_height {
        return Ok(Settlement::Pending);
    }
    if chain_hash(height).await? != hash {
        return Ok(Settlement::Pending);
    }
    Ok(Settlement::Expired {
        scanned: (height, hash),
    })
}

fn txid_from_display(txid: &str) -> Result<TxId, String> {
    let mut bytes: [u8; 32] = hex::decode(txid)
        .map_err(|e| format!("Invalid Vault deposit txid: {e}"))?
        .try_into()
        .map_err(|_| "Invalid Vault deposit txid length".to_string())?;
    bytes.reverse();
    Ok(TxId::from_bytes(bytes))
}

/// Whether the wallet holds every one of `txids` mined.
fn wallet_holds_mined(db_path: &str, txids: &[String]) -> Result<bool, String> {
    let conn = crate::wallet::db::open_readonly_conn_with_timeout(
        db_path,
        Some(crate::wallet::db::READ_DB_BUSY_TIMEOUT),
    )?;
    holds_mined(&conn, txids)
}

fn holds_mined(conn: &Connection, txids: &[String]) -> Result<bool, String> {
    if txids.is_empty() {
        return Ok(false);
    }
    let mut query = conn
        .prepare("SELECT mined_height FROM transactions WHERE txid = ?1")
        .map_err(|e| format!("Read Vault deposit transaction: {e}"))?;
    for txid in txids {
        let txid = txid_from_display(txid)?;
        let mined: Option<Option<u32>> = query
            .query_row([txid.as_ref().as_slice()], |row| row.get(0))
            .optional()
            .map_err(|e| format!("Read Vault deposit transaction: {e}"))?;
        if !matches!(mined, Some(Some(_))) {
            return Ok(false);
        }
    }
    Ok(true)
}

/// Whether any of `txids` is mined in the wallet: one mined leg means the
/// deposit reached the chain.
fn any_mined(conn: &Connection, txids: &[String]) -> Result<bool, String> {
    for txid in txids {
        if holds_mined(conn, std::slice::from_ref(txid))? {
            return Ok(true);
        }
    }
    Ok(false)
}

/// Closes `checked` as expired, revalidating in one IMMEDIATE transaction
/// the evidence its settlement used, as migration stop revalidates its
/// verified scan: the row must still be the attempt that was checked, the
/// scanned block at the verified height must be unchanged (truncation
/// removes every block above its target, so the whole verified scan below
/// it is still in place), and no leg may be mined. Returns whether it
/// closed; anything that changed leaves the attempt open.
fn close_expired(
    db_path: &str,
    network: WalletNetwork,
    intent_id: &str,
    checked: &Row,
    scanned: (u32, BlockHash),
) -> Result<bool, String> {
    let closed = with_wallet_db_write_lock("vault_deposit.close_expired", || {
        let mut connection = open_wallet_raw_conn_with_timeout(db_path, WALLET_DB_BUSY_TIMEOUT)?;
        ensure_table(&connection)?;
        proposal_locks::ensure_schema(&connection)?;
        let tx = connection
            .transaction_with_behavior(TransactionBehavior::Immediate)
            .map_err(|e| format!("Begin Vault deposit expiry: {e}"))?;
        if load(&tx, network, intent_id)?.as_ref() != Some(checked)
            || !matches!(checked.state.as_str(), STATE_SUBMITTING | STATE_RECORDED)
        {
            return Ok(false);
        }
        let local_hash = tx
            .query_row(
                "SELECT hash FROM blocks WHERE height = ?1",
                params![scanned.0],
                |row| row.get::<_, Vec<u8>>(0),
            )
            .optional()
            .map_err(|e| format!("Read verified scanned block: {e}"))?;
        if local_hash.as_deref() != Some(scanned.1 .0.as_slice()) {
            return Ok(false);
        }
        if any_mined(&tx, &checked.txids)? {
            return Ok(false);
        }
        tx.execute(
            &format!("DELETE FROM {TABLE} WHERE network = ?1 AND intent_id = ?2"),
            params![network_name(network), intent_id],
        )
        .map_err(|e| format!("Close expired Vault deposit attempt: {e}"))?;
        proposal_locks::release_operation(&tx, &checked.operation_id)?;
        tx.commit()
            .map_err(|e| format!("Commit Vault deposit expiry: {e}"))?;
        Ok::<_, String>(true)
    })?;
    if closed {
        if let Err(error) = proposal_locks::recover_before_balance(db_path, network) {
            log::warn!("Vault deposit reservation cleanup pending: {error}");
        }
    }
    Ok(closed)
}

/// Whether the swap intent's Vault deposit may be signed, settling an open
/// attempt from the wallet and the chain the endpoint serves now: mined, it
/// becomes a result to record; expired on the current fork, it closes and
/// releases its reservation.
pub(crate) async fn attempt(
    db_path: &str,
    lightwalletd_url: &str,
    network: WalletNetwork,
    intent_id: &str,
) -> Result<Attempt, String> {
    let row = with_wallet_db_write_lock("vault_deposit.read", || {
        let conn = open_wallet_raw_conn_with_timeout(db_path, WALLET_DB_BUSY_TIMEOUT)?;
        ensure_table(&conn)?;
        load(&conn, network, intent_id)
    })?;
    let Some(row) = row else {
        return Ok(Attempt::Closed);
    };
    let txid = row.txids.first().cloned().unwrap_or_default();
    let stored_result = || {
        Attempt::Result(DepositResult {
            txid: txid.clone(),
            status: row.status.clone().unwrap_or_default(),
            message: row.message.clone(),
            notices: broadcast_notice::notices_from_json(row.notices.as_deref()),
        })
    };
    if row.state == STATE_RESULT {
        return Ok(stored_result());
    }
    let settlement = settle(
        row.expiry_height,
        || super::super::wallet_fully_scanned_block(db_path, network),
        || wallet_holds_mined(db_path, &row.txids),
        async |height| {
            super::super::current_chain_block_hash(lightwalletd_url, network, height).await
        },
    )
    .await?;
    match settlement {
        // A stale or restored intent may have lost its transaction ID.
        Settlement::Pending | Settlement::Mined if row.state == STATE_RECORDED => {
            Ok(stored_result())
        }
        Settlement::Pending => Ok(Attempt::Pending { txid }),
        Settlement::Mined => {
            with_wallet_db_write_lock("vault_deposit.record_mined", || {
                let conn = open_wallet_raw_conn_with_timeout(db_path, WALLET_DB_BUSY_TIMEOUT)?;
                ensure_table(&conn)?;
                set_result(
                    &conn,
                    network,
                    intent_id,
                    "",
                    "broadcasted",
                    None,
                    None,
                    Some(&row),
                )
            })?;
            Ok(Attempt::Result(DepositResult {
                txid,
                status: "broadcasted".into(),
                message: None,
                notices: Vec::new(),
            }))
        }
        Settlement::Expired { scanned } => {
            if close_expired(db_path, network, intent_id, &row, scanned)? {
                Ok(Attempt::Closed)
            } else {
                // The evidence changed after it was read: decide again later.
                Ok(Attempt::Pending { txid })
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use std::cell::Cell;

    use zcash_client_backend::wallet::OutputRef;
    use zcash_protocol::{consensus::BlockHeight, PoolType};

    use super::*;

    const INTENT: &str = "t1deposit";
    const NETWORK: WalletNetwork = WalletNetwork::Main;

    fn wallet() -> (tempfile::TempDir, String) {
        let directory = tempfile::tempdir().unwrap();
        let path = directory.path().join("wallet.db");
        (directory, path.to_str().unwrap().to_string())
    }

    fn reserve(path: &str, owner: LockOwner) {
        proposal_locks::persist(
            path,
            owner,
            &[OutputRef::new(
                TxId::from_bytes([9; 32]),
                PoolType::ORCHARD,
                0,
            )],
            BlockHeight::from_u32(1000),
        )
        .unwrap();
    }

    fn deposit_txid() -> TxId {
        TxId::from_bytes([7; 32])
    }

    fn row(path: &str) -> Option<Row> {
        let conn = Connection::open(path).unwrap();
        ensure_table(&conn).unwrap();
        load(&conn, NETWORK, INTENT).unwrap()
    }

    fn lock_phase(path: &str, owner: LockOwner) -> Option<(String, bool, Option<String>)> {
        Connection::open(path)
            .unwrap()
            .query_row(
                "SELECT phase, retain_until_expiry, operation_id
                 FROM vizor_send_proposal_locks WHERE owner = ?1",
                [owner.as_bytes().as_slice()],
                |row| Ok((row.get(0)?, row.get(1)?, row.get(2)?)),
            )
            .optional()
            .unwrap()
    }

    #[test]
    fn checkpoint_links_the_deposit_and_retains_its_reservation_together() {
        let (_directory, path) = wallet();
        let owner = LockOwner::new([1; 32]);
        reserve(&path, owner);

        checkpoint(
            &path,
            NETWORK,
            "account",
            INTENT,
            owner,
            &[(deposit_txid(), 1000)],
        )
        .unwrap();

        let attempt = row(&path).unwrap();
        assert_eq!(attempt.state, STATE_SUBMITTING);
        assert_eq!(attempt.txids, vec![deposit_txid().to_string()]);
        assert_eq!(attempt.expiry_height, 1000);
        // The reservation moved to the attempt and outlives this process.
        assert_eq!(
            lock_phase(&path, owner),
            Some(("signed".into(), true, Some(operation_id(INTENT))))
        );
        // One open attempt per intent: a second deposit cannot start.
        let second = LockOwner::new([2; 32]);
        reserve(&path, second);
        assert!(checkpoint(
            &path,
            NETWORK,
            "account",
            INTENT,
            second,
            &[(deposit_txid(), 1000)]
        )
        .is_err());
        assert_eq!(lock_phase(&path, second).unwrap().0, "session");
    }

    /// A deposit that never left closes only the attempt its own payment
    /// holds, with its reservation in the same transaction.
    #[test]
    fn an_unsent_deposit_closes_only_its_own_attempt() {
        let (_directory, path) = wallet();
        let owner = LockOwner::new([1; 32]);
        let other = LockOwner::new([2; 32]);
        reserve(&path, owner);
        reserve(&path, other);
        assert!(!close_unsent(&path, NETWORK, INTENT, owner).unwrap());
        checkpoint(
            &path,
            NETWORK,
            "account",
            INTENT,
            owner,
            &[(deposit_txid(), 1000)],
        )
        .unwrap();

        assert!(!close_unsent(&path, NETWORK, INTENT, other).unwrap());
        assert_eq!(row(&path).unwrap().state, STATE_SUBMITTING);
        assert_eq!(lock_phase(&path, other).unwrap().0, "session");

        assert!(close_unsent(&path, NETWORK, INTENT, owner).unwrap());
        assert_eq!(row(&path), None);
        // Released with the attempt, for recovery to unlock.
        assert_eq!(
            lock_phase(&path, owner),
            Some(("release".into(), false, Some(operation_id(INTENT))))
        );
        assert_eq!(lock_phase(&path, other).unwrap().0, "session");
    }

    /// A retry of the same signed deposit continues its attempt; nothing
    /// else does. Only one transaction with an expiry height is a deposit,
    /// so its broadcast cannot fail after a node saw it.
    #[test]
    fn a_resent_deposit_continues_its_own_attempt_only() {
        let (_directory, path) = wallet();
        let owner = LockOwner::new([1; 32]);
        reserve(&path, owner);
        let other = TxId::from_bytes([8; 32]);
        for prepared in [
            vec![],
            vec![(deposit_txid(), 0)],
            vec![(deposit_txid(), 1000), (other, 1000)],
        ] {
            assert!(checkpoint(&path, NETWORK, "account", INTENT, owner, &prepared).is_err());
        }
        assert_eq!(row(&path), None);
        assert_eq!(lock_phase(&path, owner).unwrap().0, "session");

        checkpoint(
            &path,
            NETWORK,
            "account",
            INTENT,
            owner,
            &[(deposit_txid(), 1000)],
        )
        .unwrap();
        let attempt = row(&path).unwrap();
        checkpoint(
            &path,
            NETWORK,
            "account",
            INTENT,
            owner,
            &[(deposit_txid(), 1000)],
        )
        .unwrap();
        assert_eq!(row(&path), Some(attempt.clone()));
        for (account, prepared) in [
            ("account", (other, 1000)),
            ("account", (deposit_txid(), 1001)),
            ("another", (deposit_txid(), 1000)),
        ] {
            assert!(checkpoint(&path, NETWORK, account, INTENT, owner, &[prepared]).is_err());
        }
        let second = LockOwner::new([2; 32]);
        reserve(&path, second);
        assert!(checkpoint(
            &path,
            NETWORK,
            "account",
            INTENT,
            second,
            &[(deposit_txid(), 1000)]
        )
        .is_err());
        // A result is no longer resendable.
        set_result(
            &Connection::open(&path).unwrap(),
            NETWORK,
            INTENT,
            "",
            "broadcasted",
            None,
            None,
            None,
        )
        .unwrap();
        assert!(checkpoint(
            &path,
            NETWORK,
            "account",
            INTENT,
            owner,
            &[(deposit_txid(), 1000)]
        )
        .is_err());
        assert_eq!(row(&path).unwrap().state, STATE_RESULT);
    }

    #[test]
    fn a_failed_reservation_transfer_leaves_no_attempt() {
        let (_directory, path) = wallet();
        // No reservation to transfer: the row must roll back with it.
        let missing = LockOwner::new([3; 32]);
        let conn = Connection::open(&path).unwrap();
        proposal_locks::ensure_schema(&conn).unwrap();
        assert!(checkpoint(
            &path,
            NETWORK,
            "account",
            INTENT,
            missing,
            &[(deposit_txid(), 1000)]
        )
        .is_err());
        assert!(row(&path).is_none());
    }

    #[tokio::test]
    async fn killed_after_broadcast_the_attempt_stays_open() {
        let (_directory, path) = wallet();
        let owner = LockOwner::new([1; 32]);
        reserve(&path, owner);
        checkpoint(
            &path,
            NETWORK,
            "account",
            INTENT,
            owner,
            &[(deposit_txid(), 1000)],
        )
        .unwrap();
        // The network accepted it; the process died before record_result.
        // On restore the wallet has not seen it yet and the chain is below
        // its expiry: no new signature.
        let settled = settle(
            row(&path).unwrap().expiry_height,
            || Ok(Some((990, BlockHash([1; 32])))),
            || Ok(false),
            async |_| Ok(BlockHash([1; 32])),
        )
        .await
        .unwrap();
        assert_eq!(settled, Settlement::Pending);
        assert_eq!(row(&path).unwrap().txids, vec![deposit_txid().to_string()]);
        assert!(lock_phase(&path, owner).unwrap().1);
    }

    #[tokio::test]
    async fn a_sync_step_between_the_reads_never_settles_a_mined_deposit_as_expired() {
        // Sync is one block short of the expiry, and that block mines the
        // deposit. The block and the scan advance land right after the mined
        // read.
        let scanned_height = Cell::new(999u32);
        let mined = Cell::new(false);
        let reads = std::cell::RefCell::new(Vec::new());
        let check = || {
            settle(
                1000,
                || {
                    reads.borrow_mut().push("scan");
                    Ok(Some((scanned_height.get(), BlockHash([1; 32]))))
                },
                || {
                    reads.borrow_mut().push("mined");
                    let seen = mined.get();
                    mined.set(true);
                    scanned_height.set(1000);
                    Ok(seen)
                },
                async |_| Ok(BlockHash([1; 32])),
            )
        };
        assert_eq!(check().await.unwrap(), Settlement::Pending);
        assert_eq!(*reads.borrow(), ["scan", "mined"]);
        assert_eq!(check().await.unwrap(), Settlement::Mined);
    }

    #[tokio::test]
    async fn a_scan_past_expiry_on_a_replaced_fork_never_settles_expired() {
        let scanned = (1005, BlockHash([1; 32]));
        let replaced = settle(
            1000,
            || Ok(Some(scanned)),
            || Ok(false),
            async |height| {
                assert_eq!(height, 1005);
                Ok(BlockHash([2; 32]))
            },
        )
        .await
        .unwrap();
        assert_eq!(replaced, Settlement::Pending);
        let current = settle(
            1000,
            || Ok(Some(scanned)),
            || Ok(false),
            async |_| Ok(BlockHash([1; 32])),
        )
        .await
        .unwrap();
        assert_eq!(current, Settlement::Expired { scanned });
        // A height-zero expiry never expires.
        let no_expiry = settle(
            0,
            || Ok(Some(scanned)),
            || Ok(false),
            async |_| Ok(BlockHash([1; 32])),
        )
        .await
        .unwrap();
        assert_eq!(no_expiry, Settlement::Pending);
    }

    #[test]
    fn a_result_waits_for_acknowledgment_and_an_uncertain_one_keeps_its_reservation() {
        let (_directory, path) = wallet();
        let owner = LockOwner::new([1; 32]);
        reserve(&path, owner);
        checkpoint(
            &path,
            NETWORK,
            "account",
            INTENT,
            owner,
            &[(deposit_txid(), 1000)],
        )
        .unwrap();
        // Acknowledging before a result is refused: the deposit may be out.
        assert!(acknowledge(&path, NETWORK, INTENT, &deposit_txid().to_string()).is_err());
        let result = StoreAndBroadcastPcztsResult {
            txids: deposit_txid().to_string(),
            status: "broadcast_unknown".into(),
            broadcasted_count: 0,
            total_count: 1,
            message: None,
            broadcast_failure_kind: None,
            frozen_pool: None,
            notices: Vec::new(),
        };
        record_result(&path, NETWORK, INTENT, &deposit_txid().to_string(), &result).unwrap();
        assert_eq!(row(&path).unwrap().state, STATE_RESULT);
        acknowledge(&path, NETWORK, INTENT, &deposit_txid().to_string()).unwrap();
        let recorded = row(&path).unwrap();
        assert_eq!(recorded.state, STATE_RECORDED);
        assert!(acknowledge(&path, NETWORK, INTENT, "another-txid").is_err());
        acknowledge(&path, NETWORK, INTENT, &deposit_txid().to_string()).unwrap();
        assert_eq!(row(&path).unwrap(), recorded);
        // As for a Ledger acknowledgment: a broadcast that may be on the
        // network keeps its inputs retained until expiry.
        let (phase, retain, _) = lock_phase(&path, owner).unwrap();
        assert_ne!(phase, "release");
        assert!(retain);
    }

    #[test]
    fn a_broadcast_whose_storage_failed_keeps_its_inputs_until_expiry() {
        use transparent::bundle::{OutPoint, TxOut};
        use zcash_client_backend::{
            data_api::{OutputLockStore, WalletRead, WalletWrite},
            wallet::WalletTransparentOutput,
        };
        use zcash_keys::keys::{ReceiverRequirement, UnifiedAddressRequest};
        use zcash_protocol::value::Zatoshis;

        let (_directory, path) = wallet();
        let network = WalletNetwork::Test;
        let seed = crate::wallet::keys::mnemonic_to_seed(&crate::wallet::keys::generate_mnemonic())
            .unwrap();
        let (uuid, _) = crate::wallet::keys::init_db_and_create_account(
            &path,
            network,
            &seed,
            Some(2_000_000),
            "test",
        )
        .unwrap();
        let account = crate::wallet::keys::parse_account_uuid(&uuid).unwrap();
        let mut db = super::super::super::open_wallet_db(&path, network).unwrap();
        db.update_chain_tip(BlockHeight::from_u32(2_000_010))
            .unwrap();
        let request = UnifiedAddressRequest::custom(
            ReceiverRequirement::Require,
            ReceiverRequirement::Require,
            ReceiverRequirement::Require,
        )
        .unwrap();
        let address = *db
            .get_last_generated_address_matching(account, request)
            .unwrap()
            .unwrap()
            .transparent()
            .unwrap();
        let expiry = BlockHeight::from_u32(2_000_100);
        let input = [4u8; 32];
        let output = OutputRef::new(TxId::from_bytes(input), PoolType::TRANSPARENT, 0);
        db.put_received_transparent_utxo(
            &WalletTransparentOutput::from_parts(
                OutPoint::new(input, 0),
                TxOut::new(Zatoshis::const_from_u64(100_000), address.script().into()),
                Some(BlockHeight::from_u32(2_000_001)),
                None,
                None,
                None,
            )
            .unwrap(),
        )
        .unwrap();
        let owner = LockOwner::new([1; 32]);
        db.lock_outputs(std::slice::from_ref(&output), owner, expiry)
            .unwrap();
        proposal_locks::persist(&path, owner, &[output], expiry).unwrap();
        drop(db);
        let locked = || -> bool {
            Connection::open(&path)
                .unwrap()
                .query_row(
                    "SELECT lock_owner IS NOT NULL FROM transparent_received_outputs",
                    [],
                    |row| row.get(0),
                )
                .unwrap()
        };

        // Broadcast accepted, both wallet-storage paths failed: Rust keeps
        // the reservation and reports it.
        checkpoint(
            &path,
            network,
            &uuid,
            INTENT,
            owner,
            &[(deposit_txid(), 2_000_100)],
        )
        .unwrap();
        let result = StoreAndBroadcastPcztsResult {
            txids: deposit_txid().to_string(),
            status: "broadcasted_storage_failed".into(),
            broadcasted_count: 1,
            total_count: 1,
            message: Some("Broadcast succeeded but local storage failed".into()),
            broadcast_failure_kind: None,
            frozen_pool: None,
            notices: Vec::new(),
        };
        record_result(&path, network, INTENT, &deposit_txid().to_string(), &result).unwrap();
        acknowledge(&path, network, INTENT, &deposit_txid().to_string()).unwrap();

        // The intent recorded it, yet the submitted inputs stay reserved.
        let conn = Connection::open(&path).unwrap();
        assert_eq!(
            load(&conn, network, INTENT).unwrap().unwrap().state,
            STATE_RECORDED
        );
        assert!(locked());
        assert!(lock_phase(&path, owner).unwrap().1);

        // Across a restart they stay reserved through the expiry block, and
        // are released once the chain passes it.
        let conn = Connection::open(&path).unwrap();
        conn.execute(
            "UPDATE vizor_send_proposal_locks SET session_id = zeroblob(16)",
            [],
        )
        .unwrap();
        for (tip, still_locked) in [(2_000_099, true), (2_000_100, false)] {
            let mut db = super::super::super::open_wallet_db(&path, network).unwrap();
            db.update_chain_tip(BlockHeight::from_u32(tip)).unwrap();
            drop(db);
            proposal_locks::recover_previous_process(&path, network).unwrap();
            assert_eq!(locked(), still_locked, "chain tip {tip}");
        }
    }

    #[test]
    fn an_expired_refusal_closes_the_attempt() {
        let (_directory, path) = wallet();
        let owner = LockOwner::new([1; 32]);
        reserve(&path, owner);
        checkpoint(
            &path,
            NETWORK,
            "account",
            INTENT,
            owner,
            &[(deposit_txid(), 1000)],
        )
        .unwrap();
        let result = StoreAndBroadcastPcztsResult {
            txids: deposit_txid().to_string(),
            status: "expired".into(),
            broadcasted_count: 0,
            total_count: 1,
            message: None,
            broadcast_failure_kind: None,
            frozen_pool: None,
            notices: Vec::new(),
        };
        record_result(&path, NETWORK, INTENT, &deposit_txid().to_string(), &result).unwrap();
        assert!(row(&path).is_none());
    }

    #[test]
    fn late_result_cannot_change_replacement_attempt() {
        let (_directory, path) = wallet();
        let scanned = (1005, BlockHash([1; 32]));
        chain_tables(&path, scanned);
        let old = LockOwner::new([1; 32]);
        reserve(&path, old);
        checkpoint(
            &path,
            NETWORK,
            "account",
            INTENT,
            old,
            &[(deposit_txid(), 1000)],
        )
        .unwrap();
        let checked = row(&path).unwrap();
        assert!(close_expired(&path, NETWORK, INTENT, &checked, scanned).unwrap());
        let new = LockOwner::new([2; 32]);
        reserve(&path, new);
        let replacement = TxId::from_bytes([8; 32]);
        checkpoint(
            &path,
            NETWORK,
            "account",
            INTENT,
            new,
            &[(replacement, 1100)],
        )
        .unwrap();
        let expected = row(&path).unwrap();
        for status in ["expired", "broadcasted", "broadcast_unknown"] {
            let result = StoreAndBroadcastPcztsResult {
                txids: deposit_txid().to_string(),
                status: status.into(),
                broadcasted_count: u32::from(status == "broadcasted"),
                total_count: 1,
                message: None,
                broadcast_failure_kind: None,
                frozen_pool: None,
                notices: vec![],
            };
            assert!(
                !record_result(&path, NETWORK, INTENT, &deposit_txid().to_string(), &result)
                    .unwrap()
            );
            assert_eq!(row(&path), Some(expected.clone()));
            assert_eq!(lock_phase(&path, new).unwrap().0, "signed");
        }
        // A late acknowledgment must also leave the replacement alone.
        assert!(acknowledge(&path, NETWORK, INTENT, &deposit_txid().to_string()).is_err());
        assert_eq!(row(&path), Some(expected));
    }

    /// The wallet tables the expiry recheck reads.
    fn chain_tables(path: &str, scanned: (u32, BlockHash)) {
        let conn = Connection::open(path).unwrap();
        conn.execute_batch(
            "CREATE TABLE blocks (height INTEGER PRIMARY KEY, hash BLOB NOT NULL);
             CREATE TABLE transactions (txid BLOB PRIMARY KEY, mined_height INTEGER);",
        )
        .unwrap();
        conn.execute(
            "INSERT INTO blocks (height, hash) VALUES (?1, ?2)",
            params![scanned.0, scanned.1 .0.as_slice()],
        )
        .unwrap();
    }

    #[test]
    fn legacy_deposits_survive_upgrade_and_acknowledgment_then_expire() {
        let (_directory, path) = wallet();
        let conn = Connection::open(&path).unwrap();
        conn.execute_batch(
            "CREATE TABLE vizor_vault_deposit_attempts (
                network TEXT NOT NULL,
                intent_id TEXT NOT NULL,
                account_uuid TEXT NOT NULL,
                operation_id TEXT NOT NULL,
                txids TEXT NOT NULL,
                expiry_height INTEGER NOT NULL,
                state TEXT NOT NULL CHECK(state IN ('submitting', 'result')),
                status TEXT,
                message TEXT,
                notices TEXT,
                PRIMARY KEY (network, intent_id)
            );",
        )
        .unwrap();
        conn.execute(
            &format!(
                "INSERT INTO {TABLE} VALUES
                 ('main', ?1, 'alice', ?2, ?3, 1000, 'result', 'broadcast_unknown', 'pending', '[]'),
                 ('test', ?1, 'bob', ?2, ?4, 1100, 'submitting', NULL, NULL, NULL)"
            ),
            params![INTENT, operation_id(INTENT), deposit_txid().to_string(), TxId::from_bytes([8; 32]).to_string()],
        )
        .unwrap();
        let mut result = load(&conn, NETWORK, INTENT).unwrap().unwrap();
        let pending = load(&conn, WalletNetwork::Test, INTENT).unwrap().unwrap();

        // The first operation on the old wallet may itself be an acknowledgment.
        acknowledge(&path, NETWORK, INTENT, &deposit_txid().to_string()).unwrap();
        result.state = STATE_RECORDED.into();
        ensure_table(&conn).unwrap();
        assert_eq!(
            load(&conn, NETWORK, INTENT).unwrap().as_ref(),
            Some(&result)
        );
        assert_eq!(
            load(&conn, WalletNetwork::Test, INTENT).unwrap(),
            Some(pending.clone())
        );
        assert!(conn
            .execute(&format!("UPDATE {TABLE} SET state = 'invalid'"), [])
            .is_err());

        let scanned = (1005, BlockHash([1; 32]));
        chain_tables(&path, scanned);
        assert!(close_expired(&path, NETWORK, INTENT, &result, scanned).unwrap());
        assert_eq!(load(&conn, NETWORK, INTENT).unwrap(), None);
        assert_eq!(
            load(&conn, WalletNetwork::Test, INTENT).unwrap(),
            Some(pending)
        );
        let tx = conn.unchecked_transaction().unwrap();
        assert_eq!(
            delete_for_account_with_tx(&tx, WalletNetwork::Test, "bob").unwrap(),
            1
        );
    }

    #[test]
    fn only_verified_expiry_reopens_a_recorded_order() {
        let (_directory, path) = wallet();
        let scanned = (1005, BlockHash([1; 32]));
        chain_tables(&path, scanned);
        let first = LockOwner::new([1; 32]);
        reserve(&path, first);
        checkpoint(
            &path,
            NETWORK,
            "account",
            INTENT,
            first,
            &[(deposit_txid(), 1000)],
        )
        .unwrap();
        let conn = Connection::open(&path).unwrap();
        set_result(&conn, NETWORK, INTENT, "", "broadcasted", None, None, None).unwrap();
        acknowledge(&path, NETWORK, INTENT, &deposit_txid().to_string()).unwrap();
        let recorded = row(&path).unwrap();
        let second = LockOwner::new([2; 32]);
        reserve(&path, second);
        let replacement = [(TxId::from_bytes([8; 32]), 1100)];
        let replace = || checkpoint(&path, NETWORK, "account", INTENT, second, &replacement);
        assert!(replace().is_err());
        assert!(!close_unsent(&path, NETWORK, INTENT, first).unwrap());
        assert!(!close_expired(
            &path,
            NETWORK,
            INTENT,
            &recorded,
            (1005, BlockHash([2; 32]))
        )
        .unwrap());
        assert!(replace().is_err());
        assert!(close_expired(&path, NETWORK, INTENT, &recorded, scanned).unwrap());
        replace().unwrap();
    }

    #[test]
    fn an_overlapping_check_cannot_close_a_newer_attempt() {
        let (_directory, path) = wallet();
        let scanned = (1005, BlockHash([1; 32]));
        chain_tables(&path, scanned);
        let first = LockOwner::new([1; 32]);
        reserve(&path, first);
        checkpoint(
            &path,
            NETWORK,
            "account",
            INTENT,
            first,
            &[(deposit_txid(), 1000)],
        )
        .unwrap();
        let checked = row(&path).unwrap();
        // Another check closed it meanwhile, and a replacement was signed and
        // checkpointed for the same intent.
        assert!(close_expired(&path, NETWORK, INTENT, &checked, scanned).unwrap());
        let second = LockOwner::new([2; 32]);
        reserve(&path, second);
        let replacement = TxId::from_bytes([8; 32]);
        checkpoint(
            &path,
            NETWORK,
            "account",
            INTENT,
            second,
            &[(replacement, 1100)],
        )
        .unwrap();

        // The older check now returns expired for the attempt it read.
        assert!(!close_expired(&path, NETWORK, INTENT, &checked, scanned).unwrap());
        assert_eq!(row(&path).unwrap().txids, vec![replacement.to_string()]);
        assert_eq!(lock_phase(&path, second).unwrap().0, "signed");
    }

    #[test]
    fn a_reorg_or_mined_deposit_after_the_check_keeps_the_attempt_open() {
        let (_directory, path) = wallet();
        let scanned = (1005, BlockHash([1; 32]));
        chain_tables(&path, scanned);
        let owner = LockOwner::new([1; 32]);
        reserve(&path, owner);
        checkpoint(
            &path,
            NETWORK,
            "account",
            INTENT,
            owner,
            &[(deposit_txid(), 1000)],
        )
        .unwrap();
        let checked = row(&path).unwrap();
        let conn = Connection::open(&path).unwrap();

        // Sync replaced the verified block after the chain check.
        conn.execute(
            "UPDATE blocks SET hash = ?1 WHERE height = 1005",
            params![[2u8; 32].as_slice()],
        )
        .unwrap();
        assert!(!close_expired(&path, NETWORK, INTENT, &checked, scanned).unwrap());
        assert!(row(&path).is_some());

        // The block is back, but sync stored the deposit mined meanwhile.
        conn.execute(
            "UPDATE blocks SET hash = ?1 WHERE height = 1005",
            params![scanned.1 .0.as_slice()],
        )
        .unwrap();
        conn.execute(
            "INSERT INTO transactions (txid, mined_height) VALUES (?1, 1001)",
            params![deposit_txid().as_ref().as_slice()],
        )
        .unwrap();
        assert!(!close_expired(&path, NETWORK, INTENT, &checked, scanned).unwrap());
        assert!(row(&path).is_some());
        assert!(lock_phase(&path, owner).unwrap().1);

        // Unchanged evidence closes it and releases the reservation.
        conn.execute("DELETE FROM transactions", []).unwrap();
        assert!(close_expired(&path, NETWORK, INTENT, &checked, scanned).unwrap());
        assert!(row(&path).is_none());
    }

    #[test]
    fn deposit_txid_reads_back_in_storage_order() {
        let txid = TxId::from_bytes(core::array::from_fn(|i| i as u8));
        assert_eq!(txid_from_display(&txid.to_string()).unwrap(), txid);
    }
}
