//! Limited recovery of history straddling a stored birthday. A publication
//! can suggest a range to query privately, never a chain rewind or a balance.
use super::*;
use serde::Deserialize;
use zakura_pir_client::transparent::{HttpExchange, HttpFailure, HttpReply, HttpRequest};
use zcash_client_backend::data_api::transparent_ledger::CandidateBlocker;

#[derive(Deserialize)]
struct Map {
    shards: Vec<Shard>,
}

#[derive(Deserialize)]
struct Shard {
    start_height: u32,
    end_height: u32,
}

/// Observe the map already fetched by Zakura. Only a completed, trusted,
/// settled pass uses the hint. The retry still verifies every shard anchor.
pub(super) struct ObserveMap<'a, E> {
    pub inner: E,
    pub floor: Option<u32>,
    pub start: &'a Mutex<Option<u32>>,
}

impl<E: HttpExchange> HttpExchange for ObserveMap<'_, E> {
    fn send(&self, request: &HttpRequest) -> Result<HttpReply, HttpFailure> {
        let reply = self.inner.send(request)?;
        if request.template == "/transparent/v1/filters/shards" {
            *self.start.lock().unwrap() = self.floor.and_then(|floor| {
                let map: Map = serde_json::from_slice(&reply.body).ok()?;
                map.shards
                    .into_iter()
                    .find(|s| s.start_height <= floor && floor <= s.end_height)
                    .map(|s| s.start_height)
            });
        }
        Ok(reply)
    }
}

pub(super) enum Action {
    None,
    Extend(u32),
    Queued,
    Stalled,
}

/// Retain a widened window across subsequent syncs and restarts. Use the
/// wallet's supported coverage so rewind and revision withdrawal remove the
/// hint along with the evidence. Never rely on the hint for activation.
pub(super) fn covered_start(path: &str, account: AccountUuid) -> Result<Option<u32>, SyncError> {
    let conn = crate::wallet::db::open_readonly_conn_with_timeout(
        path,
        Some(crate::wallet::db::READ_DB_BUSY_TIMEOUT),
    )
    .map_err(SyncError::db)?;
    conn.query_row(
        "SELECT MIN(c.from_height) FROM accounts a
         JOIN tpir_coverage c ON c.account_id=a.id
         WHERE a.uuid=?1 AND c.supported=1 AND c.from_height<a.birthday_height",
        [account.expose_uuid().as_bytes().as_slice()],
        |r| r.get(0),
    )
    .map_err(|e| SyncError::db(format!("Read historical coverage: {e}")))
}

/// A pre-birthday public receipt is independent evidence, even if already
/// spent. Never let a private server invent an arbitrarily deep rescan.
fn public_start(path: &str, account: AccountUuid) -> Result<Option<u32>, SyncError> {
    let conn = crate::wallet::db::open_readonly_conn_with_timeout(
        path,
        Some(crate::wallet::db::READ_DB_BUSY_TIMEOUT),
    )
    .map_err(SyncError::db)?;
    conn.query_row(
        "SELECT MIN(t.mined_height) FROM accounts a
         JOIN transparent_received_outputs o ON o.account_id=a.id
         JOIN tpir_output_origins origin ON origin.output_id=o.id AND origin.origin=0
         JOIN transactions t ON t.id_tx=o.transaction_id
         WHERE a.uuid=?1 AND t.mined_height>0 AND t.mined_height<a.birthday_height
         AND NOT EXISTS (SELECT 1 FROM tpir_receive_events r WHERE r.account_id=a.id
           AND r.txid=t.txid AND r.output_index=o.output_index AND r.mined_height IS NOT NULL)",
        [account.expose_uuid().as_bytes().as_slice()],
        |r| r.get(0),
    )
    .map_err(|e| SyncError::db(format!("Read historical transparent evidence: {e}")))
}

pub(super) fn decide(
    db: &WalletDatabase,
    path: &str,
    account: AccountUuid,
    shard_start: u32,
    requested: u32,
    extended: bool,
) -> Result<Action, SyncError> {
    let snapshot = db
        .transparent_ledger_snapshot(account, crate::wallet::confirmations_policy())
        .map_err(db_error)?;
    let mut unresolved = false;
    let mut legacy = false;
    for blocker in snapshot.blockers {
        match blocker {
            RecoveryBlocker::NotActivated => (),
            RecoveryBlocker::Recovery(CandidateBlocker::UnresolvedSpends) => unresolved = true,
            RecoveryBlocker::LegacyDiscrepancy => legacy = true,
            // In particular, a lagging publication, incomplete window or a
            // newer tip is a reason to wait, not evidence of missing history.
            _ => return Ok(Action::None),
        }
    }
    if !unresolved && !legacy {
        return Ok(Action::None);
    }
    let known = public_start(path, account)?;
    if !unresolved && known.is_none() {
        return Ok(Action::None);
    }
    if !extended {
        if let Some(height) = known.filter(|&h| h < shard_start) {
            // Use a previous shard only when the wallet already scanned it.
            if db
                .get_block_hash(height.into())
                .map_err(db_error)?
                .is_some()
            {
                return Ok(Action::Extend(height));
            }
            if queue_public_history(path, account, height)? {
                return Ok(Action::Queued);
            }
        }
        if shard_start < requested {
            return Ok(Action::Extend(if unresolved {
                shard_start
            } else {
                known.unwrap_or(shard_start).max(shard_start)
            }));
        }
    }
    Ok(Action::Stalled)
}

/// Reuse the durable historical scan queue only for a locally recorded public
/// output. A PIR-only observation may never move an account's chain birthday.
fn queue_public_history(path: &str, account: AccountUuid, height: u32) -> Result<bool, SyncError> {
    use crate::wallet::db::{open_wallet_raw_conn_with_timeout, SYNC_DB_BUSY_TIMEOUT};
    use crate::wallet::shielded_history::TABLE;
    use zcash_protocol::consensus::{NetworkUpgrade, Parameters};
    if WalletNetwork::Main
        .activation_height(NetworkUpgrade::Sapling)
        .is_none_or(|h| height < u32::from(h))
    {
        return Ok(false);
    }
    with_wallet_db_write_lock("sync_engine.queue_public_history", || {
        let conn =
            open_wallet_raw_conn_with_timeout(path, SYNC_DB_BUSY_TIMEOUT).map_err(SyncError::db)?;
        conn.execute(
            &format!(
                "INSERT INTO {TABLE}(account_uuid,oldest_height)
           SELECT a.uuid,?2 FROM accounts a WHERE a.uuid=?1 AND a.birthday_height>?2
           AND EXISTS(SELECT 1 FROM transparent_received_outputs o
             JOIN tpir_output_origins src ON src.output_id=o.id AND src.origin=0
             JOIN transactions t ON t.id_tx=o.transaction_id
             WHERE o.account_id=a.id AND t.mined_height=?2)
           ON CONFLICT(account_uuid) DO UPDATE SET oldest_height=excluded.oldest_height,
           scan_start=NULL,recovery_tip=NULL WHERE excluded.oldest_height<{TABLE}.oldest_height"
            ),
            rusqlite::params![account.expose_uuid().as_bytes().as_slice(), height],
        )
        .map(|changed| changed > 0)
        .map_err(|e| SyncError::db(format!("Queue historical receipt: {e}")))
    })
}
