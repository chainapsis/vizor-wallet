//! Expired transactions whose outcome only a status lookup can show.
//!
//! Compact blocks do not show a transaction without a shielded part of this
//! wallet, such as the payment round of a TEX send, so scanning past its
//! expiry height does not prove that it was not mined. The backend queues a
//! status lookup for each, but stops offering it 100 blocks past expiry. A
//! wallet that was closed for that long would never ask.
//!
//! Private queries never ask publicly. There the account's private ledger
//! shows such a transaction, through the spend of its transparent input.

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
/// and [`uncovered_private_spends`] applies instead.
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

/// The transactions whose expiry the private ledger cannot settle yet: they
/// spend a transparent output of the wallet, and the ledger does not cover its
/// address from the block that funded it through their expiry height. Recovery
/// starts at the account's birthday, so nothing earlier is required. Only that
/// address counts, so one derived later does not reopen a settled transaction.
fn uncovered_private_spends(conn: &rusqlite::Connection) -> Result<HashSet<TxId>, String> {
    let read = || -> rusqlite::Result<HashSet<TxId>> {
        // Only an active ledger, not suspended, records its spends in history.
        let mut inputs = conn.prepare_cached(
            "SELECT t.txid, MAX(a.birthday_height, IFNULL(f.mined_height, 0)),
                    t.expiry_height, o.account_id, o.script,
                    EXISTS (SELECT 1 FROM tpir_active_accounts l
                            WHERE l.account_id = o.account_id)
                    AND NOT EXISTS (SELECT 1 FROM tpir_quarantined_accounts l
                                    WHERE l.account_id = o.account_id)
             FROM tx_retrieval_queue q
             JOIN transactions t ON t.txid = q.txid
             JOIN transparent_received_output_spends s ON s.transaction_id = t.id_tx
             JOIN transparent_received_outputs o ON o.id = s.transparent_received_output_id
             JOIN transactions f ON f.id_tx = o.transaction_id
             JOIN accounts a ON a.id = o.account_id
             WHERE q.query_type = 0 AND t.mined_height IS NULL AND t.expiry_height > 0",
        )?;
        let mut coverage = conn.prepare_cached(
            "SELECT from_height, through_height FROM tpir_coverage
             WHERE account_id = ?1 AND script = ?2 AND supported = 1
             ORDER BY from_height",
        )?;
        let mut uncovered = HashSet::new();
        let mut rows = inputs.query([])?;
        while let Some(row) = rows.next()? {
            let mut next: i64 = row.get(1)?;
            let expiry: i64 = row.get(2)?;
            let records: bool = row.get(5)?;
            if records {
                let key = (row.get::<_, i64>(3)?, row.get::<_, Vec<u8>>(4)?);
                let mut ranges = coverage.query(key)?;
                while let Some(range) = ranges.next()? {
                    if range.get::<_, i64>(0)? > next {
                        break;
                    }
                    next = next.max(range.get::<_, i64>(1)? + 1);
                }
            }
            if !records || next <= expiry {
                uncovered.insert(TxId::from_bytes(row.get(0)?));
            }
        }
        Ok(uncovered)
    };
    read().map_err(|e| format!("Read private coverage: {e}"))
}

/// Shows an expired transaction as pending until its outcome is known: from
/// its public lookup, or from the private ledger under Private queries.
pub(super) fn hold_unsettled_expiry(
    conn: &rusqlite::Connection,
    db_path: &str,
    network: WalletNetwork,
    bases: &mut [TxBase],
) -> Result<(), String> {
    if !bases.iter().any(|base| base.expired_unmined) {
        return Ok(());
    }
    let mode = wallet_db_on(conn, db_path, network)
        .applied_transparent_policy()
        .map_err(|e| format!("Read transparent policy: {e}"))?
        .mode;
    let unsettled = if private_queries_active(db_path, network) || !mode.retains_public_authority()
    {
        uncovered_private_spends(conn)?
    } else {
        unsettled_public_statuses(conn, db_path, network)?
    };
    for base in bases.iter_mut().filter(|base| base.expired_unmined) {
        base.expired_unmined = !unsettled
            .iter()
            .any(|txid| txid.as_ref().as_slice() == base.txid.as_slice());
    }
    Ok(())
}
