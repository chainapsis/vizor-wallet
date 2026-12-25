//! Consume durable historical-note hints at scan boundaries, never inside ingestion.
use super::*;
use crate::wallet::shielded_history::{self, Request, TABLE};

pub(super) fn queued(db: &mut WalletDatabase) -> Result<bool, SyncError> {
    // Reuse the scanner's connection for the healthy fast path. In particular,
    // do not open another SQLite connection or inspect note tables per batch.
    db.transactionally_with_extension(|_, ext| {
        let installed: bool = ext.query_row(
            "SELECT EXISTS(SELECT 1 FROM sqlite_master WHERE type='table' AND name='ext_vizor_shielded_history_recovery')",
            [], |r| r.get(0),
        )?;
        if !installed { return Ok(false); }
        ext.query_row(
            "SELECT EXISTS(SELECT 1 FROM ext_vizor_shielded_history_recovery WHERE scan_start IS NULL)",
            [], |r| r.get::<_,bool>(0),
        )
    }).map_err(|e:rusqlite::Error|SyncError::db(e.to_string()))
}

pub(super) async fn apply(
    path: &str,
    network: WalletNetwork,
    db: &mut WalletDatabase,
    client: &mut CompactTxStreamerClient<Channel>,
    tip: u64,
    should_exit: &impl Fn() -> bool,
) -> Result<bool, SyncError> {
    if !queued(db)? {
        return Ok(false);
    }
    let requests = shielded_history::requests(
        &open_readonly_conn_with_timeout(path, Some(SYNC_DB_BUSY_TIMEOUT))
            .map_err(SyncError::db)?,
    )
    .map_err(|e| SyncError::db(format!("Read historical shielded work: {e}")))?;
    let mut changed = false;
    for request in requests {
        if should_exit() {
            return Ok(changed);
        }
        if u64::from(request.height) > tip {
            return Err(SyncError::other(
                "Historical shielded note is above the chain tip",
            ));
        }
        let start = tree_states::restore_birthday(network, u64::from(request.height));
        let start = block_height_from_u64(start, "historical shielded scan start")?;
        let state = match local_batch_start_state(network, start)? {
            Some(state) => state,
            None => tokio::select! {
                biased;
                _ = watch_for_exit(should_exit) => return Ok(changed),
                result = get_tree_state(client, u64::from(u32::from(start - 1))) => {
                    result?.to_chain_state()
                        .map_err(|e| SyncError::parse(format!("Historical tree state: {e}")))?
                }
            },
        };
        if should_exit() {
            return Ok(changed);
        }
        if state.block_height() != start - 1 {
            return Err(SyncError::parse(
                "Historical tree state returned the wrong height",
            ));
        }
        crate::wallet::voting::snapshot_changes::record(path, u64::from(u32::from(start)));
        let applied = with_wallet_db_write_lock("sync_engine.expand_shielded_history", || {
            // Existing transparent observations and rebroadcast evidence are governed by
            // the same rewind invalidation as account import / reorg recovery.
            invalidate_transparent_checks_before_rewind(path)?;
            ledger_discovery::invalidate_for_rewind(path, db, state.block_height())
                .map_err(|e| SyncError::db(format!("invalidate transparent refresh: {e}")))?;
            apply_request(db, &request, state, tip)
        })?;
        if applied {
            transparent_ledger::history_expanded(path, request.account);
            changed = true;
        }
    }
    Ok(changed)
}

fn apply_request(
    db: &mut WalletDatabase,
    request: &Request,
    state: chain::ChainState,
    tip: u64,
) -> Result<bool, SyncError> {
    let start = u32::from(state.block_height()) + 1;
    db.transactionally_with_extension(|db, ext| {
        let current = ext.query_row(
            &format!(
                "SELECT EXISTS(SELECT 1 FROM {TABLE}
                WHERE account_uuid=?1 AND oldest_height=?2 AND scan_start IS NULL)"
            ),
            params![
                request.account.expose_uuid().as_bytes().as_slice(),
                request.height
            ],
            |r| r.get::<_, bool>(0),
        )?;
        if !current {
            return Ok(false);
        }
        // A crash after rewind must not restore the old completed job or
        // skip witness verification when the replacement scan reaches its tip.
        clear_witness_check_clean_marker(ext)
            .map_err(|e| rusqlite::Error::ToSqlConversionFailure(Box::new(e)))?;
        for key in progress_work::PROGRESS_JOB_KEYS {
            ext.execute("DELETE FROM ext_vizor_sync_meta WHERE key=?1", [key])?;
        }
        db.rewind_to_chain_state(state, std::iter::once(request.account).collect())
            .map_err(|e| rusqlite::Error::ToSqlConversionFailure(Box::new(e)))?;
        ext.execute(
            &format!("UPDATE {TABLE} SET scan_start=?2,recovery_tip=?3 WHERE account_uuid=?1"),
            params![
                request.account.expose_uuid().as_bytes().as_slice(),
                start,
                tip
            ],
        )?;
        Ok(true)
    })
    .map_err(|e: rusqlite::Error| SyncError::db(format!("Expand shielded history: {e}")))
}

/// The Rust owner retains its sync lease through late historical discoveries.
/// Successful continuation does not consume the transient-error retry budget.
pub(super) async fn continue_runs<R, F, P, S>(
    mut run: R,
    mut pending: P,
    stopped: S,
) -> Result<(), SyncError>
where
    R: FnMut() -> F,
    F: Future<Output = Result<(), SyncError>>,
    P: FnMut() -> Result<bool, SyncError>,
    S: Fn() -> bool,
{
    loop {
        run().await?;
        if stopped() || !pending()? {
            return Ok(());
        }
    }
}

pub(super) fn needs_rewind(path: &str) -> Result<bool, SyncError> {
    let conn =
        open_readonly_conn_with_timeout(path, Some(SYNC_DB_BUSY_TIMEOUT)).map_err(SyncError::db)?;
    shielded_history::requests(&conn)
        .map(|r| !r.is_empty())
        .map_err(|e| SyncError::db(e.to_string()))
}

pub(super) fn finish(path: &str, tip: u64) -> Result<HistoryCompletion, SyncError> {
    with_wallet_db_write_lock("sync_engine.finish_shielded_history", || {
        let conn =
            open_wallet_raw_conn_with_timeout(path, SYNC_DB_BUSY_TIMEOUT).map_err(SyncError::db)?;
        let tx = conn
            .unchecked_transaction()
            .map_err(|e| SyncError::db(e.to_string()))?;
        let outcome = shielded_history::finish(
            &tx,
            u32::try_from(tip).map_err(|e| SyncError::parse(e.to_string()))?,
        )
        .map_err(|e| SyncError::db(format!("Shielded history remains unverified: {e}")))?;
        tx.commit().map_err(|e| SyncError::db(e.to_string()))?;
        Ok(outcome)
    })
}

#[cfg(test)]
mod tests;
