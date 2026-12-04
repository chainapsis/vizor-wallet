//! Durable reservations of standard external P2PKH children for withdrawals.
//! Discovery keeps tracking every reserved address, including abandoned reviews.
use rusqlite::{Connection, OptionalExtension, TransactionBehavior};
use std::{
    collections::HashSet,
    sync::{LazyLock, Mutex},
};
use zcash_keys::keys::transparent::gap_limits::GapLimits;

use super::{
    db::{
        open_existing_wallet_raw_conn_with_timeout, open_readonly_conn_with_timeout,
        with_wallet_db_write_lock, READ_DB_BUSY_TIMEOUT, WALLET_DB_BUSY_TIMEOUT,
    },
    keys::{self, ExternalTransparentAddress},
};

/// Read the receive list directly when this wallet has withdrawal reservations.
/// The shared receive cache also drives discovery and may still contain an
/// address reserved since its last refresh.
pub(crate) fn receive_addresses(
    db_path: &str,
    account: Option<&str>,
) -> Result<Option<Vec<ExternalTransparentAddress>>, String> {
    let conn = open_readonly_conn_with_timeout(db_path, Some(READ_DB_BUSY_TIMEOUT))?;
    let exists: bool = conn.query_row(
        "SELECT EXISTS(SELECT 1 FROM sqlite_schema WHERE name='ext_vizor_withdrawal_addresses')",
        [], |row| row.get(0),
    ).map_err(|e| e.to_string())?;
    if !exists {
        return Ok(None);
    }
    let mut addresses = keys::external_transparent_receive_addresses(&conn, account)?;
    let mut query = conn
        .prepare("SELECT address FROM ext_vizor_withdrawal_addresses")
        .map_err(|e| e.to_string())?;
    let reserved = query
        .query_map([], |row| row.get::<_, String>(0))
        .map_err(|e| e.to_string())?
        .collect::<Result<std::collections::HashSet<_>, _>>()
        .map_err(|e| e.to_string())?;
    addresses.retain(|a| !reserved.contains(&a.address));
    Ok(Some(addresses))
}

/// The database keeps a destination out of Receive for good. This lease
/// keeps it out of other live withdrawal reviews until discard or execution.
pub(crate) struct Reservation {
    db_path: String,
    pub(crate) address: String,
}

static LIVE: LazyLock<Mutex<HashSet<(String, String)>>> = LazyLock::new(Default::default);

impl Drop for Reservation {
    fn drop(&mut self) {
        LIVE.lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner)
            .remove(&(self.db_path.clone(), self.address.clone()));
    }
}

pub(crate) fn reserve(db_path: &str, account: &str) -> Result<Reservation, String> {
    with_wallet_db_write_lock("withdrawal.reserve", || {
        let mut conn = open_existing_wallet_raw_conn_with_timeout(db_path, WALLET_DB_BUSY_TIMEOUT)?;
        let tx = conn
            .transaction_with_behavior(TransactionBehavior::Immediate)
            .map_err(|e| e.to_string())?;
        let mut live = LIVE
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner);
        let held: rusqlite::vtab::array::Array = std::rc::Rc::new(
            live.iter()
                .filter(|(path, _)| path == db_path)
                .map(|(_, address)| address.clone().into())
                .collect(),
        );
        let address = reserve_in_transaction(&tx, account, held)?;
        tx.commit().map_err(|e| e.to_string())?;
        live.insert((db_path.to_owned(), address.clone()));
        Ok(Reservation {
            db_path: db_path.to_owned(),
            address,
        })
    })
}

fn reserve_in_transaction(
    conn: &Connection,
    account: &str,
    held: rusqlite::vtab::array::Array,
) -> Result<String, String> {
    let uuid = keys::parse_account_uuid(account)?;
    let uuid = uuid.expose_uuid();
    conn.execute_batch(
        "CREATE TABLE IF NOT EXISTS ext_vizor_withdrawal_addresses (
        address TEXT PRIMARY KEY NOT NULL,
        account_uuid BLOB NOT NULL REFERENCES accounts(uuid) ON DELETE CASCADE
    );
    CREATE TABLE IF NOT EXISTS ext_vizor_withdrawal_history (
        address TEXT PRIMARY KEY NOT NULL REFERENCES ext_vizor_withdrawal_addresses(address) ON DELETE CASCADE
    )",
    )
    .map_err(|e| e.to_string())?;
    // Stay inside the initial restore window. Even if all earlier receipts
    // have been spent, a seed restore can discover the withdrawal output.
    // Keep the first unpaid child available to ordinary Receive, which could
    // already have displayed it without recording an exposure.
    let address: String = conn.query_row(
        "SELECT a.cached_transparent_receiver_address
         FROM addresses a JOIN accounts acct ON acct.id = a.account_id
         LEFT JOIN ext_vizor_withdrawal_addresses saved
           ON saved.address = a.cached_transparent_receiver_address AND saved.account_uuid = acct.uuid
         WHERE acct.uuid = ?1 AND a.key_scope = 0 AND a.exposed_at_height IS NULL
           AND a.transparent_child_index < ?2
           AND (saved.address IS NOT NULL OR a.transparent_child_index > (
             SELECT MIN(b.transparent_child_index) FROM addresses b
             WHERE b.account_id = a.account_id AND b.key_scope = 0
               AND b.cached_transparent_receiver_address IS NOT NULL
               AND NOT EXISTS (SELECT 1 FROM transparent_received_outputs o WHERE o.address_id = b.id)
               AND NOT EXISTS (SELECT 1 FROM ext_vizor_withdrawal_addresses r WHERE r.address = b.cached_transparent_receiver_address)))
           AND a.cached_transparent_receiver_address IS NOT NULL
           AND NOT EXISTS (SELECT 1 FROM transparent_received_outputs o WHERE o.address_id = a.id)
           AND NOT EXISTS (SELECT 1 FROM ext_vizor_withdrawal_history h WHERE h.address = a.cached_transparent_receiver_address)
           AND a.cached_transparent_receiver_address NOT IN rarray(?3)
           AND NOT EXISTS (SELECT 1 FROM sent_notes s WHERE s.to_address = a.cached_transparent_receiver_address)
         ORDER BY (saved.address IS NULL), a.transparent_child_index LIMIT 1",
        rusqlite::params![uuid.as_bytes(), GapLimits::default().external(), held], |row| row.get(0),
    ).optional().map_err(|e| e.to_string())?.ok_or("No fresh address available inside the account restore window")?;
    conn.execute(
        "INSERT INTO ext_vizor_withdrawal_addresses(address, account_uuid) VALUES (?1, ?2) ON CONFLICT(address) DO NOTHING",
        rusqlite::params![address, uuid.as_bytes()],
    )
    .map_err(|e| e.to_string())?;
    Ok(address)
}

/// Positive chain history permanently disqualifies this reserved destination.
pub(crate) fn retire(db_path: &str, account: &str, address: &str) -> Result<(), String> {
    with_wallet_db_write_lock("withdrawal.retire", || {
        let conn = open_existing_wallet_raw_conn_with_timeout(db_path, WALLET_DB_BUSY_TIMEOUT)?;
        let uuid = keys::parse_account_uuid(account)?;
        conn.execute("INSERT OR IGNORE INTO ext_vizor_withdrawal_history(address) SELECT address FROM ext_vizor_withdrawal_addresses WHERE address = ?1 AND account_uuid = ?2",
            rusqlite::params![address, uuid.expose_uuid().as_bytes()]).map_err(|e| e.to_string())?;
        Ok(())
    })
}

pub(crate) fn check_local(db_path: &str, account: &str, address: &str) -> Result<(), String> {
    let conn = open_readonly_conn_with_timeout(db_path, Some(READ_DB_BUSY_TIMEOUT))?;
    let uuid = keys::parse_account_uuid(account)?;
    let valid: bool = conn.query_row(
        "SELECT EXISTS (SELECT 1 FROM ext_vizor_withdrawal_addresses r
         JOIN accounts acct ON acct.uuid = r.account_uuid
         JOIN addresses a ON a.account_id = acct.id AND a.cached_transparent_receiver_address = r.address
         WHERE r.address = ?1 AND r.account_uuid = ?2 AND a.key_scope = 0
           AND NOT EXISTS (SELECT 1 FROM ext_vizor_withdrawal_history h WHERE h.address = r.address)
           AND NOT EXISTS (SELECT 1 FROM transparent_received_outputs o WHERE o.address_id = a.id)
           AND NOT EXISTS (SELECT 1 FROM sent_notes s WHERE s.to_address = r.address))",
        rusqlite::params![address, uuid.expose_uuid().as_bytes()], |row| row.get(0),
    ).map_err(|e| e.to_string())?;
    if valid {
        Ok(())
    } else {
        Err("Withdrawal address is no longer unused in this wallet".into())
    }
}
