//! Durable, event-driven recovery of owned shielded notes found before an account birthday.
//!
//! Only unpositioned positive notes need this check. Compact scanning supplies positions,
//! so its hot path does not query any extra tables. Triggers cover every raw-transaction
//! writer (including late status updates); the initial audit runs once per database.
use rusqlite::Connection;
use zcash_client_sqlite::AccountUuid;

pub(crate) const TABLE: &str = "ext_vizor_shielded_history_recovery";
const POOLS: [&str; 3] = ["sapling", "orchard", "ironwood"];

pub(crate) fn exists(conn: &Connection) -> rusqlite::Result<bool> {
    conn.query_row(
        "SELECT EXISTS(SELECT 1 FROM sqlite_master WHERE type='table' AND name=?1)",
        [TABLE],
        |r| r.get(0),
    )
}

/// Called after library migrations, under the wallet write lock. Installation, the
/// one-time legacy audit and observation of future writes commit together.
pub(crate) fn initialize(conn: &Connection) -> rusqlite::Result<()> {
    if exists(conn)? {
        return Ok(());
    }
    let tx = conn.unchecked_transaction()?;
    tx.execute_batch(&format!(
        "CREATE TABLE {TABLE} (
            account_uuid BLOB PRIMARY KEY NOT NULL,
            oldest_height INTEGER NOT NULL,
            scan_start INTEGER,
            recovery_tip INTEGER
         );
         CREATE TABLE IF NOT EXISTS ext_vizor_sync_meta (key TEXT PRIMARY KEY NOT NULL, value TEXT NOT NULL);
         CREATE TABLE IF NOT EXISTS ext_vizor_balance_cache (
            account_uuid BLOB PRIMARY KEY NOT NULL, network TEXT NOT NULL,
            version INTEGER NOT NULL, payload TEXT NOT NULL);
         CREATE TRIGGER vizor_shielded_recovery_insert AFTER INSERT ON {TABLE} BEGIN
            DELETE FROM ext_vizor_balance_cache WHERE account_uuid=NEW.account_uuid;
            INSERT INTO ext_vizor_sync_meta VALUES ('sync_in_progress','1')
                ON CONFLICT(key) DO UPDATE SET value='1';
         END;
         CREATE TRIGGER vizor_shielded_recovery_update AFTER UPDATE ON {TABLE} BEGIN
            DELETE FROM ext_vizor_balance_cache WHERE account_uuid=NEW.account_uuid;
            INSERT INTO ext_vizor_sync_meta VALUES ('sync_in_progress','1')
                ON CONFLICT(key) DO UPDATE SET value='1';
         END;
         CREATE TRIGGER vizor_shielded_recovery_delete_account AFTER DELETE ON accounts BEGIN
            DELETE FROM {TABLE} WHERE account_uuid=OLD.uuid;
         END;"
    ))?;
    for pool in POOLS {
        // One-time-key restore has its own explicit prebirthday exclusion policy.
        let ordinary = if pool == "ironwood" {
            "AND n.one_time_key_id IS NULL"
        } else {
            ""
        };
        let select = format!(
            "SELECT a.uuid, t.mined_height FROM {pool}_received_notes n
             JOIN accounts a ON a.id=n.account_id JOIN transactions t ON t.id_tx=n.transaction_id
             WHERE n.value>0 AND n.commitment_tree_position IS NULL
             {ordinary} AND t.mined_height>0 AND t.mined_height<a.birthday_height"
        );
        let upsert = format!(
            "ON CONFLICT(account_uuid) DO UPDATE SET
                oldest_height=excluded.oldest_height, scan_start=NULL, recovery_tip=NULL
             WHERE excluded.oldest_height<{TABLE}.oldest_height"
        );
        for event in ["INSERT", "UPDATE"] {
            let one_time = if pool == "ironwood" {
                "AND NEW.one_time_key_id IS NULL"
            } else {
                ""
            };
            tx.execute_batch(&format!(
                "CREATE TRIGGER vizor_{pool}_historical_note_{event}
                 AFTER {event} ON {pool}_received_notes
                 WHEN NEW.value>0 AND NEW.commitment_tree_position IS NULL {one_time}
                 BEGIN INSERT INTO {TABLE}(account_uuid,oldest_height)
                    {select} AND n.id=NEW.id {upsert}; END;"
            ))?;
        }
        tx.execute_batch(&format!(
            "CREATE TRIGGER vizor_{pool}_historical_mined
             AFTER UPDATE OF mined_height ON transactions
             WHEN NEW.mined_height>0 AND NEW.mined_height IS NOT OLD.mined_height
             BEGIN INSERT INTO {TABLE}(account_uuid,oldest_height)
                {select} AND t.id_tx=NEW.id_tx {upsert}; END;
             INSERT INTO {TABLE}(account_uuid,oldest_height) {select} {upsert};"
        ))?;
    }
    tx.commit()
}

/// Small account-keyed lookup, never an audit of wallet notes.
pub(crate) fn pending_account(conn: &Connection, uuid: &[u8]) -> rusqlite::Result<bool> {
    if !exists(conn)? {
        return Ok(false);
    }
    conn.query_row(
        &format!("SELECT EXISTS(SELECT 1 FROM {TABLE} WHERE account_uuid=?1)"),
        [uuid],
        |r| r.get(0),
    )
}

pub(crate) fn pending(conn: &Connection) -> rusqlite::Result<bool> {
    if !exists(conn)? {
        return Ok(false);
    }
    conn.query_row(&format!("SELECT EXISTS(SELECT 1 FROM {TABLE})"), [], |r| {
        r.get(0)
    })
}

#[derive(Debug)]
pub(crate) struct Request {
    pub account: AccountUuid,
    pub height: u32,
}

pub(crate) fn requests(conn: &Connection) -> rusqlite::Result<Vec<Request>> {
    if !exists(conn)? {
        return Ok(Vec::new());
    }
    let mut stmt=conn.prepare(&format!(
        "SELECT r.account_uuid, r.oldest_height FROM {TABLE} r
         JOIN accounts a ON a.uuid=r.account_uuid WHERE r.scan_start IS NULL ORDER BY r.oldest_height"))?;
    let rows = stmt.query_map([], |r| {
        let bytes: Vec<u8> = r.get(0)?;
        let uuid = uuid::Uuid::from_slice(&bytes).map_err(|e| {
            rusqlite::Error::FromSqlConversionFailure(0, rusqlite::types::Type::Blob, Box::new(e))
        })?;
        Ok(Request {
            account: AccountUuid::from_uuid(uuid),
            height: r.get(1)?,
        })
    })?;
    rows.collect()
}

#[derive(Debug, PartialEq, Eq)]
#[must_use]
pub(crate) enum HistoryCompletion {
    Complete,
    NeedsRewind,
}

/// Only call once the compact queue and enhancement checkpoint have drained.
/// Validate affected accounts once, not every normal scan batch.
pub(crate) fn finish(conn: &Connection, tip: u32) -> rusqlite::Result<HistoryCompletion> {
    if !pending(conn)? {
        return Ok(HistoryCompletion::Complete);
    }
    // A separate transaction lookup can queue more history right up to the
    // completion write lock. Keep every request for the next scan boundary.
    if !requests(conn)?.is_empty() {
        return Ok(HistoryCompletion::NeedsRewind);
    }
    // Rewind can temporarily clear mined heights, so note rows alone cannot
    // prove completion. Persist recovery until all replay work has drained.
    let scanning: bool = conn.query_row(
        "SELECT EXISTS(SELECT 1 FROM scan_queue WHERE priority>10)",
        [],
        |r| r.get(0),
    )?;
    if scanning {
        return Err(rusqlite::Error::InvalidQuery);
    }
    for pool in POOLS {
        let ordinary = if pool == "ironwood" {
            "AND n.one_time_key_id IS NULL"
        } else {
            ""
        };
        let unresolved: bool = conn.query_row(
            &format!(
                "SELECT EXISTS(SELECT 1 FROM {pool}_received_notes n
             JOIN transactions t ON t.id_tx=n.transaction_id JOIN accounts a ON a.id=n.account_id
             JOIN {TABLE} r ON r.account_uuid=a.uuid
             WHERE n.value>0 {ordinary} AND t.mined_height BETWEEN r.scan_start AND ?1
             AND (n.nf IS NULL OR n.commitment_tree_position IS NULL))"
            ),
            [tip],
            |r| r.get(0),
        )?;
        if unresolved {
            return Err(rusqlite::Error::InvalidQuery);
        }
    }
    conn.execute(
        &format!("DELETE FROM {TABLE} WHERE scan_start IS NOT NULL"),
        [],
    )?;
    Ok(HistoryCompletion::Complete)
}

#[cfg(test)]
mod tests;
