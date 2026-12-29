//! Expired transactions whose outcome only a status lookup can show.
//!
//! Compact blocks do not show a transaction without a shielded part of this
//! wallet, such as the payment round of a TEX send, so scanning past its
//! expiry height does not prove that it was not mined. The backend queues a
//! status lookup for each, but stops offering it 100 blocks past expiry. A
//! wallet that was closed for that long would never ask.

use std::collections::HashSet;

use zcash_client_backend::data_api::transparent_ledger::TransparentLedgerRead;
use zcash_primitives::transaction::TxId;

use super::TxBase;
use crate::wallet::db::wallet_db_on;
use crate::wallet::network::WalletNetwork;
use crate::wallet::sync_engine::enhancement::private_queries_active;

/// The transactions with an expiry height that still owe the wallet a public
/// answer from that height or later. An answer removes the queued lookup.
///
/// Empty while Private queries are on: their status is never asked publicly,
/// and private recovery settles it instead.
pub(crate) fn unsettled_public_statuses(
    conn: &rusqlite::Connection,
    db_path: &str,
    network: WalletNetwork,
) -> Result<HashSet<TxId>, String> {
    let policy = wallet_db_on(conn, db_path, network)
        .applied_transparent_policy()
        .map_err(|e| format!("Read transparent policy: {e}"))?;
    if private_queries_active(db_path, network) || !policy.mode.retains_public_authority() {
        return Ok(HashSet::new());
    }
    let generation =
        i64::try_from(policy.generation).map_err(|e| format!("Transparent policy: {e}"))?;
    conn.prepare_cached(
        "SELECT t.txid
         FROM tx_retrieval_queue q
         JOIN transactions t ON t.txid = q.txid
         WHERE q.query_type = 0
           AND q.policy_generation = ?1
           AND t.mined_height IS NULL
           AND t.expiry_height > 0
           AND COALESCE(t.confirmed_unmined_at_height, 0) < t.expiry_height
           AND NOT EXISTS (
               SELECT 1 FROM tx_reconfirmation_receipts r
               WHERE r.transaction_id = t.id_tx AND r.replacement_observed = 0
           )",
    )
    .and_then(|mut stmt| {
        stmt.query_map([generation], |row| row.get(0).map(TxId::from_bytes))?
            .collect()
    })
    .map_err(|e| format!("Read unsettled statuses: {e}"))
}

/// Shows an expired transaction as pending until its lookup is answered.
pub(super) fn hold_unsettled_expiry(
    conn: &rusqlite::Connection,
    db_path: &str,
    network: WalletNetwork,
    bases: &mut [TxBase],
) -> Result<(), String> {
    if !bases.iter().any(|base| base.expired_unmined) {
        return Ok(());
    }
    let unsettled = unsettled_public_statuses(conn, db_path, network)?;
    for base in bases.iter_mut().filter(|base| base.expired_unmined) {
        base.expired_unmined = !unsettled
            .iter()
            .any(|txid| txid.as_ref().as_slice() == base.txid.as_slice());
    }
    Ok(())
}
