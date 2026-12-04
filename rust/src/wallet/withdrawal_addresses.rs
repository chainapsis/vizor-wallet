//! Durable reservations of standard external P2PKH children for withdrawals.
//! Discovery keeps tracking every reserved address, including abandoned reviews.
use rusqlite::{Connection, OptionalExtension, TransactionBehavior};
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

/// Return the first eligible child without consuming it on a failed history lookup.
pub(crate) fn candidate(db_path: &str, account: &str) -> Result<String, String> {
    with_wallet_db_write_lock("withdrawal.candidate", || {
        let conn = open_existing_wallet_raw_conn_with_timeout(db_path, WALLET_DB_BUSY_TIMEOUT)?;
        next_child(&conn, account)
    })
}

/// The caller holds the wallet write lock. Compare again inside an immediate
/// transaction so concurrent reviews cannot expose the same external child.
pub(crate) fn reserve_checked(db_path: &str, account: &str, address: &str) -> Result<(), String> {
    let mut conn = open_existing_wallet_raw_conn_with_timeout(db_path, WALLET_DB_BUSY_TIMEOUT)?;
    let tx = conn
        .transaction_with_behavior(TransactionBehavior::Immediate)
        .map_err(|e| e.to_string())?;
    if next_child(&tx, account)? != address {
        return Err("Withdrawal address changed during review".into());
    }
    let uuid = keys::parse_account_uuid(account)?;
    tx.execute(
        "INSERT INTO ext_vizor_withdrawal_addresses(address, account_uuid) VALUES (?1, ?2)",
        rusqlite::params![address, uuid.expose_uuid().as_bytes()],
    )
    .map_err(|e| e.to_string())?;
    tx.commit().map_err(|e| e.to_string())
}

fn next_child(conn: &Connection, account: &str) -> Result<String, String> {
    let uuid = keys::parse_account_uuid(account)?;
    let uuid = uuid.expose_uuid();
    conn.execute_batch(
        "CREATE TABLE IF NOT EXISTS ext_vizor_withdrawal_addresses (
        address TEXT PRIMARY KEY NOT NULL,
        account_uuid BLOB NOT NULL REFERENCES accounts(uuid) ON DELETE CASCADE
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
         WHERE acct.uuid = ?1 AND a.key_scope = 0 AND a.exposed_at_height IS NULL
           AND a.transparent_child_index < ?2
           AND a.transparent_child_index > (
             SELECT MIN(b.transparent_child_index) FROM addresses b
             WHERE b.account_id = a.account_id AND b.key_scope = 0
               AND b.cached_transparent_receiver_address IS NOT NULL
               AND NOT EXISTS (SELECT 1 FROM transparent_received_outputs o WHERE o.address_id = b.id)
               AND NOT EXISTS (SELECT 1 FROM ext_vizor_withdrawal_addresses r WHERE r.address = b.cached_transparent_receiver_address))
           AND a.cached_transparent_receiver_address IS NOT NULL
           AND NOT EXISTS (SELECT 1 FROM transparent_received_outputs o WHERE o.address_id = a.id)
           AND NOT EXISTS (SELECT 1 FROM ext_vizor_withdrawal_addresses r WHERE r.address = a.cached_transparent_receiver_address)
         AND NOT EXISTS (SELECT 1 FROM sent_notes s WHERE s.to_address = a.cached_transparent_receiver_address)
         ORDER BY a.transparent_child_index LIMIT 1",
        rusqlite::params![uuid.as_bytes(), GapLimits::default().external()], |row| row.get(0),
    ).optional().map_err(|e| e.to_string())?.ok_or("No fresh address available inside the account restore window")?;
    Ok(address)
}

pub(crate) fn check_local(db_path: &str, account: &str, address: &str) -> Result<(), String> {
    let conn = open_readonly_conn_with_timeout(db_path, Some(READ_DB_BUSY_TIMEOUT))?;
    let uuid = keys::parse_account_uuid(account)?;
    let valid: bool = conn.query_row(
        "SELECT EXISTS (SELECT 1 FROM ext_vizor_withdrawal_addresses r
         JOIN accounts acct ON acct.uuid = r.account_uuid
         JOIN addresses a ON a.account_id = acct.id AND a.cached_transparent_receiver_address = r.address
         WHERE r.address = ?1 AND r.account_uuid = ?2 AND a.key_scope = 0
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
