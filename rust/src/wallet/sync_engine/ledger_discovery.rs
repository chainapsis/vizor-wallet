//! One-time, resumable transparent history recovery for imported Ledger accounts.
//! Subsequent address growth belongs to the ordinary UTXO sync, not this pass.
use futures::Stream;
use futures::{stream, StreamExt, TryStreamExt};
use rusqlite::{params, OptionalExtension};
use std::pin::Pin;
use tonic::transport::Channel;
use transparent::keys::TransparentKeyScope;
use zcash_client_backend::{
    data_api::{
        ll::LowLevelWalletWrite, transparent_ledger::TransparentLedgerRead,
        wallet::decrypt_and_store_transaction, Account as _, WalletRead,
    },
    proto::service::{compact_tx_streamer_client::CompactTxStreamerClient, RawTransaction},
};
use zcash_client_sqlite::{error::SqliteClientError, AccountUuid};
use zcash_keys::keys::{
    transparent::gap_limits::GapLimits, ReceiverRequirement::*, UnifiedAddressRequest,
};
use zcash_primitives::block::BlockHash;
use zcash_protocol::consensus::{BlockHeight, BranchId};

use super::enhancement::EnhancementPolicy;
use super::{next_stream_message, watch_for_exit, SyncError, TransparentLookupGate};
use crate::wallet::{
    db::{
        open_readonly_conn_with_timeout, open_wallet_raw_conn_with_timeout, wallet_db_on,
        with_wallet_db_write_lock, WalletDatabase, SYNC_DB_BUSY_TIMEOUT,
    },
    keys::{self, HardwareSignerKind},
    network::WalletNetwork,
};

const TABLE: &str = "ext_vizor_ledger_initial_discovery";
const CONCURRENCY: usize = 4;

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
struct Progress {
    next_index: u32,
    unused: u32,
}
impl Progress {
    fn advance(&mut self, used: bool) -> Result<(), SyncError> {
        self.next_index = self
            .next_index
            .checked_add(1)
            .filter(|i| *i <= 0x8000_0000)
            .ok_or_else(|| SyncError::other("Ledger discovery exhausted transparent indices"))?;
        self.unused = if used { 0 } else { self.unused + 1 };
        Ok(())
    }
    fn batch_size(self, gap: u32) -> usize {
        (gap.saturating_sub(self.unused) as usize).min(CONCURRENCY)
    }
}

fn table_exists(conn: &rusqlite::Connection) -> Result<bool, String> {
    conn.query_row(
        "SELECT EXISTS(SELECT 1 FROM sqlite_master WHERE type='table' AND name=?1)",
        [TABLE],
        |r| r.get(0),
    )
    .map_err(|e| e.to_string())
}

/// Read-only gate: a missing checkpoint means a Ledger import still needs recovery.
///
/// Ready while public transparent lookups are withheld from the wallet: its
/// public discovery cannot run then. Private recovery determines its
/// transparent authority instead, so the balance and shielding checks wait
/// for private coverage rather than this public checkpoint.
pub(crate) fn is_ready(
    db_path: &str,
    network: WalletNetwork,
    account_id: AccountUuid,
) -> Result<bool, String> {
    let conn = open_readonly_conn_with_timeout(db_path, Some(SYNC_DB_BUSY_TIMEOUT))?;
    is_ready_on(&conn, db_path, network, account_id)
}

pub(super) fn is_ready_on(
    conn: &rusqlite::Connection,
    db_path: &str,
    network: WalletNetwork,
    account_id: AccountUuid,
) -> Result<bool, String> {
    let source: Option<String> = conn
        .query_row(
            "SELECT key_source FROM accounts WHERE uuid=?1",
            [account_id.expose_uuid().as_bytes().as_slice()],
            |r| r.get(0),
        )
        .map_err(|e| e.to_string())?;
    if source.as_deref() != Some(keys::KEY_SOURCE_LEDGER) {
        return Ok(true);
    }
    // Reads honor a durable `PrivateRequired`, so a handle retains public
    // authority only when neither the selection nor the wallet withholds it.
    let mode = wallet_db_on(conn, db_path, network)
        .transparent_ledger_mode()
        .map_err(|e| e.to_string())?;
    if !mode.retains_public_authority() {
        return Ok(true);
    }
    if !table_exists(conn)? {
        return Ok(false);
    }
    conn.query_row(&format!("SELECT COUNT(*)=2 FROM {TABLE} WHERE account_uuid=?1 AND complete=2 AND key_scope IN (0,1)"), [account_id.expose_uuid().as_bytes().as_slice()], |r| r.get(0)).map_err(|e| e.to_string())
}

pub(crate) fn delete_account(conn: &rusqlite::Connection, uuid: &[u8]) -> Result<(), String> {
    if table_exists(conn)? {
        conn.execute(
            &format!("DELETE FROM {TABLE} WHERE account_uuid=?1"),
            [uuid],
        )
        .map_err(|e| e.to_string())?;
    }
    Ok(())
}

/// Rewind to the newest usable checkpoint at or below the request. A checkpoint row
/// can refer to the interior of a subtree that has already been compacted. The
/// caller first invalidates the shared UTXO cache and owns the wallet write lock.
pub(crate) fn truncate(
    db_path: &str,
    db: &mut WalletDatabase,
    requested: BlockHeight,
) -> Result<BlockHeight, SqliteClientError> {
    truncate_counting_pruned(db_path, db, requested).map(|(actual, _)| actual)
}

/// Like [`truncate`], and also returns how many attempts hit a pruned checkpoint.
fn truncate_counting_pruned(
    db_path: &str,
    db: &mut WalletDatabase,
    requested: BlockHeight,
) -> Result<(BlockHeight, u32), SqliteClientError> {
    use shardtree::error::{QueryError, ShardTreeError};
    use zcash_client_backend::data_api::WalletWrite;

    // Ledger discovery must be invalidated even when the wallet cannot rewind.
    invalidate_for_rewind(db_path, db, requested)?;
    let mut ceiling = requested;
    let mut pruned_attempts = 0;
    loop {
        // A failed pool truncation may follow writes to other pools. Roll the
        // entire attempt back before the SDK selects an earlier checkpoint.
        let result = db.transactionally_with_extension(|wallet, ext| {
            let actual = wallet.truncate_to_height(ceiling)?;
            if actual < requested {
                invalidate_discovery_above(ext, actual)?;
            }
            super::clear_witness_check_clean_marker(ext)?;
            Ok(actual)
        });
        match result {
            Ok(actual) => {
                if pruned_attempts > 0 {
                    log::warn!(
                        "rewind: requested {requested}, landed at {actual} ({} block(s) lower) \
                         after {pruned_attempts} attempt(s) hit pruned checkpoints",
                        u32::from(requested).saturating_sub(u32::from(actual)),
                    );
                } else {
                    log::info!("rewind: requested {requested}, landed at {actual}");
                }
                return Ok((actual, pruned_attempts));
            }
            Err(SqliteClientError::TruncateCommitmentTree {
                pool,
                height,
                error: ShardTreeError::Query(QueryError::CheckpointPruned),
            }) if height <= ceiling && u32::from(height) > 0 => {
                pruned_attempts += 1;
                // Each attempt repeats the whole truncation under the write
                // lock. Skip this pool's other pruned checkpoints first.
                let next = intact_checkpoint_below(db, pool, height).unwrap_or_else(|error| {
                    log::warn!(
                        "rewind: cannot inspect {pool:?} checkpoints below {height}: {error}"
                    );
                    height - 1
                });
                ceiling = next.min(height - 1);
                log::warn!(
                    "rewind: {pool:?} checkpoint leaf pruned at {height}; retrying at or below {ceiling}"
                );
            }
            Err(error) => return Err(error),
        }
    }
}

/// The newest checkpoint below `pruned` that `pool`'s tree can truncate to, or
/// the height below its oldest checkpoint when none can. This only narrows the
/// search: a wrong answer costs one more attempt or a deeper landing.
fn intact_checkpoint_below(
    db: &mut WalletDatabase,
    pool: zcash_protocol::ShieldedPool,
    pruned: BlockHeight,
) -> Result<BlockHeight, SqliteClientError> {
    use zcash_client_backend::data_api::WalletCommitmentTrees;
    use zcash_protocol::ShieldedPool;

    Ok(match pool {
        ShieldedPool::Sapling => db.with_sapling_tree_mut(|t| newest_intact_below(t, pruned))?,
        ShieldedPool::Orchard => db.with_orchard_tree_mut(|t| newest_intact_below(t, pruned))?,
        ShieldedPool::Ironwood => db
            .with_ironwood_tree_mut(|t| newest_intact_below(t, pruned))?
            .unwrap_or(pruned - 1),
    })
}

/// Applies `ShardTree::truncate_to_checkpoint`'s test to each checkpoint below
/// `pruned`, newest first: the shard holding its position must keep that leaf.
fn newest_intact_below<S, const DEPTH: u8, const SHARD_HEIGHT: u8>(
    tree: &mut shardtree::ShardTree<S, DEPTH, SHARD_HEIGHT>,
    pruned: BlockHeight,
) -> Result<BlockHeight, shardtree::error::ShardTreeError<S::Error>>
where
    S: shardtree::store::ShardStore<CheckpointId = BlockHeight>,
    S::H: incrementalmerkletree::Hashable + Clone + PartialEq,
{
    use shardtree::error::ShardTreeError;
    use shardtree::store::TreeState;

    let store = tree.store();
    let mut below = Vec::new();
    let count = store.checkpoint_count().map_err(ShardTreeError::Storage)?;
    store
        .for_each_checkpoint(count, |id, checkpoint| {
            if *id < pruned {
                below.push((*id, checkpoint.tree_state()));
            }
            Ok(())
        })
        .map_err(ShardTreeError::Storage)?;
    below.sort_unstable_by(|a, b| b.0.cmp(&a.0));
    let Some(&(oldest, _)) = below.last() else {
        return Ok(pruned - 1);
    };
    let mut shard = None;
    for (id, state) in below {
        let intact = match state {
            TreeState::Empty => true,
            TreeState::AtPosition(position) => {
                let addr = shardtree::ShardTree::<S, DEPTH, SHARD_HEIGHT>::subtree_addr(position);
                if !matches!(&shard, Some((cached, _)) if *cached == addr) {
                    let loaded = store.get_shard(addr).map_err(ShardTreeError::Storage)?;
                    shard = Some((addr, loaded));
                }
                shard
                    .as_ref()
                    .and_then(|(_, loaded)| loaded.as_ref())
                    .and_then(|loaded| loaded.truncate_to_position(position))
                    .is_some()
            }
        };
        if intact {
            return Ok(id);
        }
    }
    Ok(BlockHeight::from_u32(u32::from(oldest).saturating_sub(1)))
}

pub(super) fn invalidate_for_rewind(
    _db_path: &str,
    db: &mut WalletDatabase,
    height: BlockHeight,
) -> Result<(), SqliteClientError> {
    db.transactionally_with_extension(|_, ext| invalidate_discovery_above(ext, height))
}

fn invalidate_discovery_above(
    ext: &zcash_client_sqlite::ExtensionTransaction<'_>,
    height: BlockHeight,
) -> Result<(), SqliteClientError> {
    let exists: bool = ext.query_row(
        "SELECT EXISTS(SELECT 1 FROM sqlite_master WHERE type='table' AND name=?1)",
        [TABLE],
        |r| r.get(0),
    )?;
    if exists {
        ext.execute(
            &format!("DELETE FROM {TABLE} WHERE tip_height > ?1"),
            [u32::from(height)],
        )?;
    }
    Ok(())
}

fn ensure_table(db_path: &str) -> Result<(), SyncError> {
    with_wallet_db_write_lock("ledger_discovery.schema", || {
        let conn = open_wallet_raw_conn_with_timeout(db_path, SYNC_DB_BUSY_TIMEOUT)
            .map_err(SyncError::db)?;
        conn.execute_batch(&format!("CREATE TABLE IF NOT EXISTS {TABLE} (
            account_uuid BLOB NOT NULL, key_scope INTEGER NOT NULL CHECK(key_scope IN (0,1)),
            tip_height INTEGER NOT NULL, tip_hash BLOB NOT NULL,
            next_index INTEGER NOT NULL, unused INTEGER NOT NULL, complete INTEGER NOT NULL DEFAULT 0,
            PRIMARY KEY(account_uuid,key_scope))")).map_err(|e| SyncError::db(e.to_string()))
    })
}

fn load(
    db_path: &str,
    id: AccountUuid,
    scope: u32,
) -> Result<Option<(Progress, u32, Vec<u8>, bool)>, SyncError> {
    let conn = open_readonly_conn_with_timeout(db_path, Some(SYNC_DB_BUSY_TIMEOUT))
        .map_err(SyncError::db)?;
    conn.query_row(&format!("SELECT next_index,unused,tip_height,tip_hash,complete FROM {TABLE} WHERE account_uuid=?1 AND key_scope=?2"), params![id.expose_uuid().as_bytes().as_slice(),scope], |r| Ok((Progress { next_index:r.get(0)?, unused:r.get(1)? },r.get(2)?,r.get(3)?,r.get(4)?))).optional().map_err(|e| SyncError::db(e.to_string()))
}

fn upsert_checkpoint_sql() -> String {
    format!("INSERT INTO {TABLE} (account_uuid,key_scope,next_index,unused,tip_height,tip_hash,complete)
            SELECT ?1,?2,?3,?4,?5,?6,?7 WHERE EXISTS(SELECT 1 FROM accounts WHERE uuid=?1)
            ON CONFLICT(account_uuid,key_scope) DO UPDATE SET next_index=excluded.next_index,unused=excluded.unused,tip_height=excluded.tip_height,tip_hash=excluded.tip_hash,complete=excluded.complete")
}

/// Writes a checkpoint that marks no candidate checked: a pass's starting
/// tip, or a reset after a reorg.
fn save(
    db_path: &str,
    id: AccountUuid,
    scope: u32,
    progress: Progress,
    tip: u32,
    hash: &[u8],
    complete: bool,
) -> Result<(), SyncError> {
    with_wallet_db_write_lock("ledger_discovery.checkpoint", || {
        let conn = open_wallet_raw_conn_with_timeout(db_path, SYNC_DB_BUSY_TIMEOUT)
            .map_err(SyncError::db)?;
        conn.execute(
            &upsert_checkpoint_sql(),
            params![
                id.expose_uuid().as_bytes().as_slice(),
                scope,
                progress.next_index,
                progress.unused,
                tip,
                hash,
                complete
            ],
        )
        .map_err(|e| SyncError::db(e.to_string()))?;
        Ok(())
    })
}

/// Writes a checkpoint that marks candidates checked, or a scope complete, in
/// the SQLite transaction that reads the durable policy, so a transition by
/// another connection fails the write instead of slipping past the check.
/// Returns `false`, writing nothing, when `gate` no longer authorizes it.
#[allow(clippy::too_many_arguments)]
fn commit(
    db: &mut WalletDatabase,
    gate: &TransparentLookupGate,
    id: AccountUuid,
    scope: u32,
    progress: Progress,
    tip: u32,
    hash: &[u8],
    complete: bool,
) -> Result<bool, SyncError> {
    commit_extension(db, gate, "ledger_discovery.checkpoint", |ext| {
        ext.execute(
            &upsert_checkpoint_sql(),
            params![
                id.expose_uuid().as_bytes().as_slice(),
                scope,
                progress.next_index,
                progress.unused,
                tip,
                hash,
                complete
            ],
        )
    })
}

/// Runs `write` against Vizor's extension tables only while `gate` still
/// authorizes it, reading the policy in the same transaction.
fn commit_extension(
    db: &mut WalletDatabase,
    gate: &TransparentLookupGate,
    label: &'static str,
    write: impl FnOnce(&zcash_client_sqlite::ExtensionTransaction<'_>) -> rusqlite::Result<usize>,
) -> Result<bool, SyncError> {
    with_wallet_db_write_lock(label, || {
        db.transactionally_with_extension(|wdb, ext| {
            if !gate.permits_applied(wdb.applied_transparent_policy()?) {
                return Ok(false);
            }
            write(ext)?;
            Ok::<_, SqliteClientError>(true)
        })
    })
    .map_err(|e| SyncError::db(e.to_string()))
}

type History = Pin<Box<dyn Stream<Item = Result<RawTransaction, SyncError>> + Send>>;

trait DiscoveryRpc: Clone {
    async fn block_hash(&mut self, height: u64) -> Result<BlockHash, SyncError>;
    /// Opens `address`'s history through `gate`; `None` means withheld.
    async fn history(
        &mut self,
        gate: &TransparentLookupGate,
        address: String,
        tip: u64,
    ) -> Result<Option<History>, SyncError>;
}

impl DiscoveryRpc for CompactTxStreamerClient<Channel> {
    async fn block_hash(&mut self, height: u64) -> Result<BlockHash, SyncError> {
        super::get_compact_block_hash(self, height).await
    }
    async fn history(
        &mut self,
        gate: &TransparentLookupGate,
        address: String,
        tip: u64,
    ) -> Result<Option<History>, SyncError> {
        let Some(history) = gate.taddress_txids(self, address, 0, tip).await? else {
            return Ok(None);
        };
        Ok(Some(Box::pin(stream::try_unfold(
            history,
            |mut history| async move {
                next_stream_message(&mut history, "ledger discovery history")
                    .await
                    .map(|raw| raw.map(|raw| (raw, history)))
            },
        ))))
    }
}

/// Called by sync before its normal UTXO refresh; shares sync's cancellation
/// lifetime and the transparent policy it captured.
pub(super) async fn run(
    client: &mut CompactTxStreamerClient<Channel>,
    db: &mut WalletDatabase,
    db_path: &str,
    network: WalletNetwork,
    policy: EnhancementPolicy,
    tip: BlockHeight,
    should_exit: &impl Fn() -> bool,
) -> Result<(), SyncError> {
    run_with(client, db, db_path, network, policy, tip, should_exit).await
}

async fn run_with<R: DiscoveryRpc>(
    client: &mut R,
    db: &mut WalletDatabase,
    db_path: &str,
    network: WalletNetwork,
    policy: EnhancementPolicy,
    tip: BlockHeight,
    should_exit: &impl Fn() -> bool,
) -> Result<(), SyncError> {
    // Candidate addresses are sent to public lightwalletd; the gate authorizes
    // each history request, and every checkpoint that marks candidates checked
    // re-checks it, so nothing is queried or completed without authority.
    let gate =
        TransparentLookupGate::for_sync(policy.public_transparent_lookups(db)?, db_path, network)?;
    if !gate.is_allowed() {
        log::info!("sync: transparent policy withholds Ledger address-history discovery");
        return Ok(());
    }
    let mut accounts = Vec::new();
    for id in db
        .get_account_ids()
        .map_err(|e| SyncError::db(e.to_string()))?
    {
        let account = db
            .get_account(id)
            .map_err(|e| SyncError::db(e.to_string()))?
            .ok_or_else(|| SyncError::db("Ledger account disappeared"))?;
        if keys::hardware_signer_kind(account.source()) == Some(HardwareSignerKind::Ledger) {
            if account.ufvk().and_then(|k| k.transparent()).is_none() {
                return Err(SyncError::other(
                    "Ledger account has no transparent viewing key",
                ));
            }
            accounts.push(id);
        }
    }
    if accounts.is_empty() || should_exit() {
        return Ok(());
    }
    ensure_table(db_path)?;
    for id in accounts {
        if is_ready(db_path, network, id).map_err(SyncError::db)? {
            continue;
        }
        for (scope_code, scope, gap) in [
            (
                0,
                TransparentKeyScope::EXTERNAL,
                GapLimits::default().external(),
            ),
            (
                1,
                TransparentKeyScope::INTERNAL,
                GapLimits::default().internal(),
            ),
        ] {
            if should_exit() {
                return Ok(());
            }
            let state = load(db_path, id, scope_code)?;
            let mut scan_tip = u32::from(tip);
            let mut progress = Progress::default();
            if let Some((saved, height, hash, complete)) = state {
                if height <= scan_tip {
                    let actual = tokio::select! { biased; _ = watch_for_exit(should_exit) => return Ok(()), r = client.block_hash(u64::from(height)) => r? };
                    if actual.0.as_slice() == hash {
                        if complete {
                            continue;
                        }
                        progress = saved;
                        scan_tip = height;
                    }
                }
            }
            let hash = tokio::select! { biased; _ = watch_for_exit(should_exit) => return Ok(()), r = client.block_hash(u64::from(scan_tip)) => r? };
            if should_exit() {
                return Ok(());
            }
            save(db_path, id, scope_code, progress, scan_tip, &hash.0, false)?;
            let started = std::time::Instant::now();
            log::info!(
                "ledger discovery: account={} scope={} resume_index={} tip={}",
                id.expose_uuid(),
                scope_code,
                progress.next_index,
                scan_tip
            );
            while progress.unused < gap {
                if should_exit() {
                    return Ok(());
                }
                with_wallet_db_write_lock("ledger_discovery.addresses", || {
                    db.transactionally(|tx| {
                        tx.generate_transparent_gap_addresses(
                            id,
                            scope,
                            UnifiedAddressRequest::unsafe_custom(Allow, Allow, Require),
                        )
                    })
                })
                .map_err(|e| SyncError::db(e.to_string()))?;
                let candidates = next_candidates(
                    db_path,
                    id,
                    scope_code,
                    progress.next_index,
                    progress.batch_size(gap),
                )?;
                if candidates.first().map(|c| c.0) != Some(progress.next_index) {
                    return Err(SyncError::db(
                        "Ledger discovery candidate range is incomplete",
                    ));
                }
                // Only stream headers are acquired concurrently. Bodies are drained and stored
                // incrementally, so heavily reused addresses cannot accumulate unbounded history.
                let opening = stream::iter(candidates)
                    .map(|(index, address)| {
                        let mut client = client.clone();
                        let gate = gate.clone();
                        async move {
                            let stream =
                                client.history(&gate, address, u64::from(scan_tip)).await?;
                            Ok::<_, SyncError>((index, stream))
                        }
                    })
                    .buffered(CONCURRENCY)
                    .try_collect::<Vec<_>>();
                let streams = tokio::select! { biased; _ = watch_for_exit(should_exit) => return Ok(()), result = opening => result? };
                for (index, history) in streams {
                    if index != progress.next_index {
                        return Err(SyncError::db("Ledger discovery candidate index skipped"));
                    }
                    let Some(mut history) = history else {
                        log::info!("sync: transparent policy withholds remaining Ledger discovery");
                        return Ok(());
                    };
                    let Some(used) = store_history(
                        &mut history,
                        db,
                        network,
                        scan_tip,
                        (id, scope_code, index),
                        should_exit,
                    )
                    .await?
                    else {
                        return Ok(());
                    };
                    if should_exit() {
                        return Ok(());
                    }
                    // Answers already received are stored, but progress is not
                    // checkpointed after a transition, so a later pass under the
                    // new policy re-covers these indices.
                    progress.advance(used)?;
                    if !commit(
                        db, &gate, id, scope_code, progress, scan_tip, &hash.0, false,
                    )? {
                        return Ok(());
                    }
                    log::info!(
                        "ledger discovery: account={} scope={} index={} used={} gap={}/{} elapsed_ms={}",
                        id.expose_uuid(),
                        scope_code,
                        index,
                        used,
                        progress.unused,
                        gap,
                        started.elapsed().as_millis()
                    );
                }
            }
            // A reorg during the pass must not turn stale empty responses into completion.
            let final_hash = tokio::select! { biased; _ = watch_for_exit(should_exit) => return Ok(()), r = client.block_hash(u64::from(scan_tip)) => r? };
            if final_hash != hash {
                save(
                    db_path,
                    id,
                    scope_code,
                    Progress::default(),
                    scan_tip,
                    &final_hash.0,
                    false,
                )?;
                return Err(SyncError::other("Ledger discovery chain changed; retrying"));
            }
            if should_exit() {
                return Ok(());
            }
            // The last batch may have been answered after a transition; a
            // scope completed under stale authority would never be retried.
            if !commit(db, &gate, id, scope_code, progress, scan_tip, &hash.0, true)? {
                return Ok(());
            }
            log::info!(
                "ledger discovery: account={} scope={} complete addresses={} elapsed_ms={}",
                id.expose_uuid(),
                scope_code,
                progress.next_index,
                started.elapsed().as_millis()
            );
        }
        // Publish account readiness only after both scopes agree with the chain.
        // Scope-complete (1) is resumable; account-complete (2) opens shielding.
        for scope in 0..2 {
            let (_, height, hash, complete) = load(db_path, id, scope)?
                .ok_or_else(|| SyncError::db("Ledger recovery checkpoint missing"))?;
            if !complete {
                return Err(SyncError::db("Ledger recovery scope incomplete"));
            }
            let actual = tokio::select! { biased; _ = watch_for_exit(should_exit) => return Ok(()), r = client.block_hash(u64::from(height)) => r? };
            if actual.0.as_slice() != hash {
                if should_exit() {
                    return Ok(());
                }
                save(
                    db_path,
                    id,
                    scope,
                    Progress::default(),
                    height,
                    &actual.0,
                    false,
                )?;
                return Err(SyncError::other(
                    "Ledger recovery scope chain changed; retrying",
                ));
            }
        }
        if should_exit() {
            return Ok(());
        }
        let ready = commit_extension(db, &gate, "ledger_discovery.complete", |ext| {
            ext.execute(
                &format!("UPDATE {TABLE} SET complete=2 WHERE account_uuid=?1 AND complete=1"),
                [id.expose_uuid().as_bytes().as_slice()],
            )
        })?;
        if !ready {
            return Ok(());
        }
    }
    Ok(())
}

// Read only the next bounded child-index range, rather than decoding every
// registered receiver again for each four-address batch.
fn next_candidates(
    db_path: &str,
    id: AccountUuid,
    scope: u32,
    next_index: u32,
    limit: usize,
) -> Result<Vec<(u32, String)>, SyncError> {
    let conn = open_readonly_conn_with_timeout(db_path, Some(SYNC_DB_BUSY_TIMEOUT))
        .map_err(SyncError::db)?;
    let mut stmt = conn
        .prepare(
            "SELECT a.transparent_child_index, a.cached_transparent_receiver_address
         FROM addresses a JOIN accounts acct ON acct.id=a.account_id
         WHERE acct.uuid=?1 AND a.key_scope=?2 AND a.transparent_child_index>=?3
           AND a.cached_transparent_receiver_address IS NOT NULL
         ORDER BY a.transparent_child_index LIMIT ?4",
        )
        .map_err(|e| SyncError::db(e.to_string()))?;
    let rows = stmt
        .query_map(
            params![
                id.expose_uuid().as_bytes().as_slice(),
                scope,
                next_index,
                limit
            ],
            |r| Ok((r.get::<_, u32>(0)?, r.get::<_, String>(1)?)),
        )
        .map_err(|e| SyncError::db(e.to_string()))?;
    rows.map(|r| r.map_err(|e| SyncError::db(e.to_string())))
        .collect()
}

async fn store_history(
    history: &mut History,
    db: &mut WalletDatabase,
    network: WalletNetwork,
    tip: u32,
    context: (AccountUuid, u32, u32),
    should_exit: &impl Fn() -> bool,
) -> Result<Option<bool>, SyncError> {
    let started = std::time::Instant::now();
    let mut transactions = 0usize;
    let mut response_bytes = 0usize;
    loop {
        let raw = tokio::select! { biased; _ = watch_for_exit(should_exit) => return Ok(None), r = history.next() => r.transpose()? };
        let Some(raw) = raw else {
            log::info!(
                "ledger discovery history: account={} scope={} index={} rpc_count=1 transactions={} response_bytes={} elapsed_ms={}",
                context.0.expose_uuid(), context.1, context.2, transactions,
                response_bytes,
                started.elapsed().as_millis()
            );
            return Ok(Some(transactions > 0));
        };
        response_bytes += prost::Message::encoded_len(&raw);
        let height = u32::try_from(raw.height)
            .ok()
            .filter(|h| *h > 0 && *h <= tip)
            .ok_or_else(|| SyncError::parse("Ledger history returned an invalid mined height"))?;
        let tx = zcash_client_backend::data_api::read_history_transaction(
            &raw.data[..],
            BranchId::for_height(&network, BlockHeight::from_u32(height)),
        )
        .map_err(|e| SyncError::parse(format!("Ledger history transaction: {e}")))?;
        if should_exit() {
            return Ok(None);
        }
        with_wallet_db_write_lock("ledger_discovery.transaction", || {
            decrypt_and_store_transaction(&network, db, &tx, Some(BlockHeight::from_u32(height)))
        })
        .map_err(|e| SyncError::db(format!("Ledger history store: {e}")))?;
        transactions += 1;
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use zcash_keys::encoding::AddressCodec;
    #[test]
    fn spent_addresses_extend_the_same_gap_as_funded_addresses() {
        let mut p = Progress::default();
        for _ in 0..9 {
            p.advance(false).unwrap();
        }
        assert_eq!(p.batch_size(10), 1);
        p.advance(true).unwrap(); // History exists; current UTXO balance is irrelevant.
        assert_eq!(
            p,
            Progress {
                next_index: 10,
                unused: 0
            }
        );
        for _ in 0..10 {
            p.advance(false).unwrap();
        }
        assert_eq!(p.next_index, 20);
        assert_eq!(p.batch_size(10), 0);
    }
    #[test]
    fn scopes_follow_library_defaults_without_overquerying_tail() {
        let gaps = GapLimits::default();
        assert_eq!((gaps.external(), gaps.internal()), (10, 5));
        let p = Progress {
            next_index: 4,
            unused: 4,
        };
        assert_eq!(p.batch_size(gaps.internal()), 1);
        assert_eq!(p.batch_size(gaps.external()), 4);
    }

    #[derive(Clone)]
    struct FakeRpc {
        histories: std::sync::Arc<std::collections::HashMap<String, Vec<RawTransaction>>>,
        queries: std::sync::Arc<std::sync::Mutex<Vec<String>>>,
        fail_address: Option<String>,
        hash: u8,
    }
    impl DiscoveryRpc for FakeRpc {
        async fn block_hash(&mut self, _: u64) -> Result<BlockHash, SyncError> {
            Ok(BlockHash([self.hash; 32]))
        }
        /// Goes through the real gate, so a query is recorded only when sent.
        async fn history(
            &mut self,
            gate: &TransparentLookupGate,
            address: String,
            _: u64,
        ) -> Result<Option<History>, SyncError> {
            gate.dispatch(async {
                self.queries.lock().unwrap().push(address.clone());
                let mut items = self
                    .histories
                    .get(&address)
                    .cloned()
                    .unwrap_or_default()
                    .into_iter()
                    .map(Ok)
                    .collect::<Vec<_>>();
                if self.fail_address.as_ref() == Some(&address) {
                    items.push(Err(SyncError::other("injected stream failure")));
                }
                Box::pin(stream::iter(items)) as History
            })
            .await
        }
    }
    fn ledger_fixture() -> (
        tempfile::TempDir,
        String,
        AccountUuid,
        WalletDatabase,
        zcash_keys::keys::UnifiedFullViewingKey,
    ) {
        use secrecy::ExposeSecret;
        use zcash_client_backend::data_api::WalletWrite;
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("wallet.db").to_str().unwrap().to_owned();
        let seed=keys::mnemonic_to_seed("abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon about").unwrap();
        let ufvk = zcash_keys::keys::UnifiedSpendingKey::from_seed(
            &WalletNetwork::Main,
            seed.expose_secret(),
            zip32::AccountId::try_from(7).unwrap(),
        )
        .unwrap()
        .to_unified_full_viewing_key();
        let fp = zip32::fingerprint::SeedFingerprint::from_seed(seed.expose_secret())
            .unwrap()
            .to_bytes();
        let (uuid, _) = keys::import_hardware_account(
            &path,
            WalletNetwork::Main,
            "Ledger",
            &ufvk.encode(&WalletNetwork::Main).unwrap(),
            &fp,
            7,
            Some(2_500_000),
            HardwareSignerKind::Ledger,
        )
        .unwrap();
        let mut db = crate::wallet::db::open_wallet_db_with_timeout(
            &path,
            WalletNetwork::Main,
            SYNC_DB_BUSY_TIMEOUT,
        )
        .unwrap();
        db.update_chain_tip(BlockHeight::from_u32(2_600_000))
            .unwrap();
        (
            dir,
            path,
            keys::parse_account_uuid(&uuid).unwrap(),
            db,
            ufvk,
        )
    }
    fn payment(
        outpoint: transparent::bundle::OutPoint,
        address: transparent::address::TransparentAddress,
        height: u32,
    ) -> (RawTransaction, zcash_primitives::transaction::TxId) {
        use transparent::{
            address::Script,
            bundle::{Authorized, Bundle, TxIn, TxOut},
        };
        use zcash_primitives::transaction::{TransactionData, TxVersion};
        let tx = TransactionData::<zcash_primitives::transaction::Authorized>::from_parts(
            TxVersion::V5,
            BranchId::Nu5,
            0,
            BlockHeight::from_u32(0),
            Some(Bundle {
                vin: vec![TxIn::from_parts(outpoint, Script::default(), u32::MAX)],
                vout: vec![TxOut::new(
                    zcash_protocol::value::Zatoshis::const_from_u64(100_000),
                    address.script().into(),
                )],
                authorization: Authorized,
            }),
            None,
            None,
            None,
        )
        .freeze()
        .unwrap();
        let mut data = Vec::new();
        tx.write(&mut data).unwrap();
        (
            RawTransaction {
                data,
                height: u64::from(height),
            },
            tx.txid(),
        )
    }
    #[test]
    fn rewind_skips_retained_ironwood_checkpoints_with_pruned_leaves() {
        use std::num::NonZeroU32;
        use zcash_client_backend::data_api::{
            anchor_retention::AnchorRetentionInterval,
            testing::{
                orchard::OrchardPoolTester, pool::ShieldedPoolTester, AddressType, IronwoodFvk,
                TestBuilder,
            },
            WalletWrite,
        };
        use zcash_client_sqlite::testing::{db::TestDbFactory, BlockCache};
        use zcash_primitives::block::BlockHash;
        use zcash_protocol::value::Zatoshis;

        let mut chain = TestBuilder::new()
            .with_data_store_factory(TestDbFactory::default())
            .with_block_cache(BlockCache::new())
            .with_account_from_sapling_activation(BlockHash([0; 32]))
            .with_anchor_retention_interval(AnchorRetentionInterval::custom(
                NonZeroU32::new(16).unwrap(),
            ))
            .build();
        let other = IronwoodFvk(OrchardPoolTester::sk_to_fvk(&OrchardPoolTester::sk(
            &[42; 32],
        )));
        let start = chain.sapling_activation_height();
        // The first grid block has an action. The next two are idle and
        // borrow a position from a preceding block. More than 100 subsequent
        // action checkpoints in this batch age out their source checkpoints.
        for offset in 0..180 {
            if matches!(offset, 14 | 16 | 30 | 32) {
                chain.generate_empty_block();
            } else {
                chain.generate_next_block(
                    &other,
                    AddressType::DefaultExternal,
                    Zatoshis::const_from_u64(10_000),
                );
            }
        }
        chain.scan_cached_blocks(start, 180);
        let dir = tempfile::tempdir().unwrap();
        let file = dir.path().join("wallet.db");
        let path = file.to_str().unwrap();
        chain
            .wallet()
            .conn()
            .execute("VACUUM INTO ?1", [path])
            .unwrap();
        let mut db = crate::wallet::db::open_wallet_db_with_timeout(
            path,
            WalletNetwork::Regtest,
            SYNC_DB_BUSY_TIMEOUT,
        )
        .unwrap();
        // The backend wrote these rows itself. Each idle block's checkpoint
        // points at a leaf the batch has already merged into its parent.
        for offset in [32, 16] {
            let expected = start + offset;
            let error = db.truncate_to_height(expected).unwrap_err();
            assert!(matches!(
                error,
                SqliteClientError::TruncateCommitmentTree {
                    pool: zcash_protocol::ShieldedPool::Ironwood,
                    height,
                    error: shardtree::error::ShardTreeError::Query(
                        shardtree::error::QueryError::CheckpointPruned
                    ),
                } if height == expected
            ));
        }
        let old_tip = u64::from(u32::from(start + 179));
        super::super::mark_witness_check_clean(path, old_tip).unwrap();
        // Discovery at a skipped checkpoint must be re-done at the new tip.
        let account = chain.test_account().unwrap().id();
        ensure_table(path).unwrap();
        save(
            path,
            account,
            0,
            Progress::default(),
            u32::from(start + 16),
            &[1; 32],
            true,
        )
        .unwrap();
        assert!(load(path, account, 0).unwrap().is_some());

        // One failed attempt: the pool's other pruned checkpoint is skipped
        // without another truncation.
        let (actual, pruned_attempts) =
            truncate_counting_pruned(path, &mut db, start + 33).unwrap();
        assert_eq!((actual, pruned_attempts), (start, 1));
        assert!(load(path, account, 0).unwrap().is_none());
        // A replacement chain at the old tip must still check witnesses.
        assert!(matches!(
            super::super::witness_check_decision(
                &mut crate::wallet::db::WalletDbReader::new(path),
                old_tip,
                false,
            ),
            super::super::WitnessCheckDecision::Run(_)
        ));
        assert_eq!(
            db.block_max_scanned().unwrap().unwrap().block_height(),
            actual
        );
    }

    #[test]
    fn rewind_skips_adjacent_pruned_ironwood_checkpoints_from_a_synced_wallet() {
        use incrementalmerkletree::{Address, Level};
        use orchard::tree::MerkleHashOrchard;
        use shardtree::error::{QueryError, ShardTreeError};
        use zcash_client_backend::data_api::{WalletCommitmentTrees, WalletWrite};
        use zcash_client_sqlite::wallet::commitment_tree::Error as TreeStoreError;

        let (_dir, path, _, mut db, _) = ledger_fixture();
        // Only the geometry matters. These are the checkpoint positions and
        // covering nodes from the failed rewind; no wallet data is required.
        let checkpoints: &[(u32, u32)] = &[
            (3_592_512, 1_396_579),
            (3_592_944, 1_397_160),
            (3_592_970, 1_397_224),
            (3_592_981, 1_397_243),
            (3_593_023, 1_397_307),
            (3_593_132, 1_397_474),
            (3_593_247, 1_397_721),
            (3_593_278, 1_397_779),
            (3_593_316, 1_397_861),
            (3_593_318, 1_397_861),
            (3_593_326, 1_397_882),
            (3_593_362, 1_397_941),
            (3_593_376, 1_397_958),
        ];
        db.with_ironwood_tree_mut::<_, _, ShardTreeError<TreeStoreError>>(|tree| {
            for (level, start) in [
                (2, 1_396_576),
                (8, 1_396_992),
                (9, 1_397_248),
                (7, 1_397_760),
                (6, 1_397_888),
                (0, 1_397_958),
            ] {
                tree.insert(
                    Address::from_parts(Level::new(level), start >> level),
                    MerkleHashOrchard::from_bytes(&[0; 32]).unwrap(),
                )?;
            }
            Ok(())
        })
        .unwrap()
        .expect("Ironwood is active");

        let conn = rusqlite::Connection::open(&path).unwrap();
        for &(height, position) in checkpoints {
            conn.execute(
                "INSERT INTO blocks (height, hash, time, sapling_tree, sapling_commitment_tree_size,
                                     orchard_commitment_tree_size, ironwood_commitment_tree_size)
                 VALUES (?1, zeroblob(32), 0, X'000000', 0, 0, ?2)",
                rusqlite::params![height, position + 1],
            )
            .unwrap();
            conn.execute(
                "INSERT INTO ironwood_tree_checkpoints (checkpoint_id, position) VALUES (?1, ?2)",
                [height, position],
            )
            .unwrap();
        }
        let requested = BlockHeight::from_u32(3_593_367);
        assert!(matches!(
            db.truncate_to_height(requested),
            Err(SqliteClientError::TruncateCommitmentTree {
                pool: zcash_protocol::ShieldedPool::Ironwood,
                height,
                error: ShardTreeError::Query(QueryError::CheckpointPruned),
            }) if height == BlockHeight::from_u32(3_593_362)
        ));
        assert_eq!(
            db.block_max_scanned().unwrap().unwrap().block_height(),
            BlockHeight::from_u32(3_593_376)
        );
        // Eleven checkpoints are unusable. The twelfth ends exactly at a
        // compressed subtree boundary, so it can be retained intact. Only the
        // first is attempted; the other ten are skipped without a truncation.
        let (actual, pruned_attempts) =
            truncate_counting_pruned(&path, &mut db, requested).unwrap();
        assert_eq!(
            (actual, pruned_attempts),
            (BlockHeight::from_u32(3_592_512), 1)
        );
        assert_eq!(
            db.block_max_scanned().unwrap().unwrap().block_height(),
            actual
        );
    }

    #[test]
    fn rewind_invalidates_both_query_caches_even_after_discovery_anchor() {
        use crate::wallet::transparent_receive_cache::{self as cache};
        let (_dir, path, id, mut db, _) = ledger_fixture();
        let uuid = id.expose_uuid().to_string();
        let external = vec![keys::ExternalTransparentAddress {
            child_index: 0,
            address: "external".into(),
            has_received: false,
        }];
        let internal = vec![(0, "internal".into())];
        let plan_external = || {
            cache::plan_external_utxo_refresh(
                &path,
                WalletNetwork::Main,
                &uuid,
                &external,
                0,
                0,
                20,
                20,
            )
            .unwrap()
        };
        let plan_internal = || {
            cache::plan_internal_utxo_refresh(&path, WalletNetwork::Main, &uuid, &internal, 20, 20)
                .unwrap()
        };
        plan_external();
        plan_internal();
        cache::mark_utxo_refresh_batch_complete(
            &path,
            WalletNetwork::Main,
            &uuid,
            &[0],
            2_600_001,
            None,
        )
        .unwrap();
        cache::mark_non_external_utxo_refresh_complete(
            &path,
            WalletNetwork::Main,
            &uuid,
            &["internal".into()],
            2_600_001,
        )
        .unwrap();
        assert_eq!(plan_external()[0].start_height, 2_599_901);
        assert_eq!(plan_internal()[0].start_height, 2_599_901);
        // An early recovery anchor remains valid across this later rewind.
        ensure_table(&path).unwrap();
        for scope in [0, 1] {
            save(
                &path,
                id,
                scope,
                Progress::default(),
                2_500_000,
                &[1; 32],
                true,
            )
            .unwrap();
        }
        cache::invalidate_utxo_checks(&path).unwrap();
        invalidate_for_rewind(&path, &mut db, BlockHeight::from_u32(2_550_000)).unwrap();
        assert!(load(&path, id, 0).unwrap().is_some());
        assert_eq!(plan_external()[0].start_height, 0);
        assert_eq!(plan_internal()[0].start_height, 0);
        // A subsequent successful batch can advance normally after invalidation.
        cache::mark_non_external_utxo_refresh_complete(
            &path,
            WalletNetwork::Main,
            &uuid,
            &["internal".into()],
            2_550_001,
        )
        .unwrap();
        assert_eq!(plan_internal()[0].start_height, 2_549_901);
    }

    #[test]
    fn candidate_query_matches_library_receivers_and_limits_each_scope() {
        let (_dir, path, id, db, _) = ledger_fixture();
        let receivers = db.get_transparent_receivers(id, true, false).unwrap();
        for (code, scope) in [
            (0, TransparentKeyScope::EXTERNAL),
            (1, TransparentKeyScope::INTERNAL),
        ] {
            let mut expected = receivers
                .iter()
                .filter(|(_, m)| m.scope() == Some(scope))
                .map(|(a, m)| {
                    (
                        m.address_index().unwrap().index(),
                        a.encode(&WalletNetwork::Main),
                    )
                })
                .filter(|(i, _)| *i >= 1)
                .collect::<Vec<_>>();
            expected.sort_by_key(|c| c.0);
            expected.truncate(4);
            assert_eq!(next_candidates(&path, id, code, 1, 4).unwrap(), expected);
        }
    }

    #[tokio::test]
    async fn compatible_branch_payment_is_recorded_during_ledger_import() {
        use transparent::keys::{IncomingViewingKey, NonHardenedChildIndex};
        let (_dir, path, id, mut db, ufvk) = ledger_fixture();
        let address = ufvk
            .transparent()
            .unwrap()
            .derive_external_ivk()
            .unwrap()
            .derive_address(NonHardenedChildIndex::from_index(0).unwrap())
            .unwrap();
        let (mut received, _) = payment(
            transparent::bundle::OutPoint::new([42; 32], 0),
            address,
            2_000_000,
        );
        received.data[8..12].copy_from_slice(&0x01020304u32.to_le_bytes());
        let txid =
            zcash_client_backend::data_api::read_history_transaction(&received.data, BranchId::Nu5)
                .unwrap()
                .txid();
        let mut history: History = Box::pin(stream::iter([Ok(received)]));
        assert_eq!(
            store_history(
                &mut history,
                &mut db,
                WalletNetwork::Main,
                2_000_000,
                (id, 0, 0),
                &|| false
            )
            .await
            .unwrap(),
            Some(true)
        );
        let conn = open_readonly_conn_with_timeout(&path, Some(SYNC_DB_BUSY_TIMEOUT)).unwrap();
        let height: u32 = conn
            .query_row(
                "SELECT mined_height FROM transactions WHERE txid=?1",
                [txid.as_ref()],
                |row| row.get(0),
            )
            .unwrap();
        assert_eq!(height, 2_000_000);
    }

    #[tokio::test]
    async fn discovers_spent_history_beyond_initial_gaps_and_runs_only_once() {
        use transparent::keys::{IncomingViewingKey, NonHardenedChildIndex};
        let (_dir, path, id, mut db, ufvk) = ledger_fixture();
        let external = ufvk.transparent().unwrap().derive_external_ivk().unwrap();
        let internal = ufvk.transparent().unwrap().derive_internal_ivk().unwrap();
        let mut histories = std::collections::HashMap::new();
        for scope in 0..2 {
            let count = if scope == 0 { 13 } else { 6 };
            for i in 0..count {
                let index = NonHardenedChildIndex::from_index(i).unwrap();
                let addr = if scope == 0 {
                    external.derive_address(index).unwrap()
                } else {
                    internal.derive_address(index).unwrap()
                };
                let (received, txid) = payment(
                    transparent::bundle::OutPoint::new([i as u8 + scope * 30; 32], 0),
                    addr,
                    2_000_000,
                );
                let (spent, _) = payment(
                    transparent::bundle::OutPoint::new(*txid.as_ref(), 0),
                    transparent::address::TransparentAddress::PublicKeyHash([99; 20]),
                    2_000_001,
                );
                histories.insert(addr.encode(&WalletNetwork::Main), vec![received, spent]);
            }
        }
        let mut rpc = FakeRpc {
            histories: std::sync::Arc::new(histories),
            queries: Default::default(),
            fail_address: None,
            hash: 1,
        };
        assert!(!is_ready(&path, WalletNetwork::Main, id).unwrap());
        run_with(
            &mut rpc,
            &mut db,
            &path,
            WalletNetwork::Main,
            EnhancementPolicy::current(WalletNetwork::Main),
            BlockHeight::from_u32(2_600_000),
            &|| false,
        )
        .await
        .unwrap();
        assert!(is_ready(&path, WalletNetwork::Main, id).unwrap());
        assert_eq!(
            load(&path, id, 0).unwrap().unwrap().0,
            Progress {
                next_index: 23,
                unused: 10
            }
        );
        assert_eq!(
            load(&path, id, 1).unwrap().unwrap().0,
            Progress {
                next_index: 11,
                unused: 5
            }
        );
        assert_eq!(rpc.queries.lock().unwrap().len(), 34);
        run_with(
            &mut rpc,
            &mut db,
            &path,
            WalletNetwork::Main,
            EnhancementPolicy::current(WalletNetwork::Main),
            BlockHeight::from_u32(2_600_001),
            &|| false,
        )
        .await
        .unwrap();
        assert_eq!(rpc.queries.lock().unwrap().len(), 34);
        let conn = rusqlite::Connection::open(&path).unwrap();
        let count: i64 = conn
            .query_row(
                "SELECT COUNT(*) FROM transparent_received_output_spends",
                [],
                |r| r.get(0),
            )
            .unwrap();
        assert_eq!(count, 19);
    }
    #[tokio::test]
    async fn failed_stream_is_not_unused_and_resume_keeps_completed_indices() {
        use transparent::keys::{IncomingViewingKey, NonHardenedChildIndex};
        let (_dir, path, id, mut db, ufvk) = ledger_fixture();
        let addr = ufvk
            .transparent()
            .unwrap()
            .derive_external_ivk()
            .unwrap()
            .derive_address(NonHardenedChildIndex::from_index(3).unwrap())
            .unwrap()
            .encode(&WalletNetwork::Main);
        let mut rpc = FakeRpc {
            histories: Default::default(),
            queries: Default::default(),
            fail_address: Some(addr),
            hash: 1,
        };
        assert!(run_with(
            &mut rpc,
            &mut db,
            &path,
            WalletNetwork::Main,
            EnhancementPolicy::current(WalletNetwork::Main),
            BlockHeight::from_u32(2_600_000),
            &|| false
        )
        .await
        .is_err());
        assert_eq!(
            load(&path, id, 0).unwrap().unwrap().0,
            Progress {
                next_index: 3,
                unused: 3
            }
        );
        assert!(!is_ready(&path, WalletNetwork::Main, id).unwrap());
        drop(db);
        let mut db = crate::wallet::db::open_wallet_db_with_timeout(
            &path,
            WalletNetwork::Main,
            SYNC_DB_BUSY_TIMEOUT,
        )
        .unwrap();
        rpc.fail_address = None;
        rpc.queries.lock().unwrap().clear();
        run_with(
            &mut rpc,
            &mut db,
            &path,
            WalletNetwork::Main,
            EnhancementPolicy::current(WalletNetwork::Main),
            BlockHeight::from_u32(2_600_010),
            &|| false,
        )
        .await
        .unwrap();
        assert_eq!(rpc.queries.lock().unwrap().len(), 12);
        assert!(is_ready(&path, WalletNetwork::Main, id).unwrap());
    }
    #[tokio::test]
    async fn cancelled_discovery_does_not_create_checkpoints() {
        let (_dir, path, id, mut db, _) = ledger_fixture();
        let mut rpc = FakeRpc {
            histories: Default::default(),
            queries: Default::default(),
            fail_address: None,
            hash: 1,
        };
        run_with(
            &mut rpc,
            &mut db,
            &path,
            WalletNetwork::Main,
            EnhancementPolicy::current(WalletNetwork::Main),
            BlockHeight::from_u32(2_600_000),
            &|| true,
        )
        .await
        .unwrap();
        assert!(!is_ready(&path, WalletNetwork::Main, id).unwrap());
        assert!(rpc.queries.lock().unwrap().is_empty());
    }

    #[tokio::test]
    async fn changed_chain_restarts_partial_history_and_rewind_invalidates_completion() {
        use transparent::keys::{IncomingViewingKey, NonHardenedChildIndex};
        let (_dir, path, id, mut db, ufvk) = ledger_fixture();
        let addr = ufvk
            .transparent()
            .unwrap()
            .derive_external_ivk()
            .unwrap()
            .derive_address(NonHardenedChildIndex::from_index(3).unwrap())
            .unwrap()
            .encode(&WalletNetwork::Main);
        let mut rpc = FakeRpc {
            histories: Default::default(),
            queries: Default::default(),
            fail_address: Some(addr),
            hash: 1,
        };
        assert!(run_with(
            &mut rpc,
            &mut db,
            &path,
            WalletNetwork::Main,
            EnhancementPolicy::current(WalletNetwork::Main),
            BlockHeight::from_u32(2_600_000),
            &|| false
        )
        .await
        .is_err());
        rpc.hash = 2;
        rpc.fail_address = None;
        rpc.queries.lock().unwrap().clear();
        run_with(
            &mut rpc,
            &mut db,
            &path,
            WalletNetwork::Main,
            EnhancementPolicy::current(WalletNetwork::Main),
            BlockHeight::from_u32(2_600_001),
            &|| false,
        )
        .await
        .unwrap();
        assert_eq!(rpc.queries.lock().unwrap().len(), 15);
        assert!(is_ready(&path, WalletNetwork::Main, id).unwrap());
        // Invalidation precedes the truncate, including when the wallet cannot rewind.
        let _ = truncate(&path, &mut db, BlockHeight::from_u32(2_599_999));
        assert!(!is_ready(&path, WalletNetwork::Main, id).unwrap());
        let conn = rusqlite::Connection::open(&path).unwrap();
        delete_account(&conn, id.expose_uuid().as_bytes()).unwrap();
        assert!(load(&path, id, 0).unwrap().is_none());
    }

    #[tokio::test]
    async fn resume_revalidates_finished_scope_before_publishing_account_ready() {
        use transparent::keys::{IncomingViewingKey, NonHardenedChildIndex};
        let (_dir, path, id, mut db, ufvk) = ledger_fixture();
        let addr = ufvk
            .transparent()
            .unwrap()
            .derive_internal_ivk()
            .unwrap()
            .derive_address(NonHardenedChildIndex::ZERO)
            .unwrap()
            .encode(&WalletNetwork::Main);
        let mut rpc = FakeRpc {
            histories: Default::default(),
            queries: Default::default(),
            fail_address: Some(addr),
            hash: 1,
        };
        assert!(run_with(
            &mut rpc,
            &mut db,
            &path,
            WalletNetwork::Main,
            EnhancementPolicy::current(WalletNetwork::Main),
            BlockHeight::from_u32(2_600_000),
            &|| false
        )
        .await
        .is_err());
        assert!(load(&path, id, 0).unwrap().unwrap().3);
        assert!(!is_ready(&path, WalletNetwork::Main, id).unwrap());
        rpc.hash = 2;
        rpc.fail_address = None;
        rpc.queries.lock().unwrap().clear();
        run_with(
            &mut rpc,
            &mut db,
            &path,
            WalletNetwork::Main,
            EnhancementPolicy::current(WalletNetwork::Main),
            BlockHeight::from_u32(2_600_001),
            &|| false,
        )
        .await
        .unwrap();
        assert_eq!(rpc.queries.lock().unwrap().len(), 15);
        assert!(is_ready(&path, WalletNetwork::Main, id).unwrap());
    }

    #[tokio::test]
    async fn private_transparent_policy_withholds_discovery_without_completing_it() {
        use zcash_client_backend::data_api::transparent_ledger::{
            TransparentLedgerMode, TransparentLedgerWrite,
        };
        let (_dir, path, id, mut db, _) = ledger_fixture();
        crate::wallet::db::open_wallet_db_with_timeout(
            &path,
            WalletNetwork::Main,
            SYNC_DB_BUSY_TIMEOUT,
        )
        .unwrap()
        .apply_transparent_policy(TransparentLedgerMode::PrivateRequired)
        .unwrap();
        let mut rpc = FakeRpc {
            histories: Default::default(),
            queries: Default::default(),
            fail_address: None,
            hash: 1,
        };
        let tip = BlockHeight::from_u32(2_600_000);
        // A Public handle opened before the transition resolves under the
        // stricter policy, so discovery is withheld on it too.
        run_with(
            &mut rpc,
            &mut db,
            &path,
            WalletNetwork::Main,
            EnhancementPolicy::current(WalletNetwork::Main),
            tip,
            &|| false,
        )
        .await
        .unwrap();
        // A handle opened after it honors the durable policy, so discovery is
        // withheld: it succeeds without a query.
        let mut db = crate::wallet::db::open_wallet_db_with_timeout(
            &path,
            WalletNetwork::Main,
            SYNC_DB_BUSY_TIMEOUT,
        )
        .unwrap();
        run_with(
            &mut rpc,
            &mut db,
            &path,
            WalletNetwork::Main,
            EnhancementPolicy::current(WalletNetwork::Main),
            tip,
            &|| false,
        )
        .await
        .unwrap();

        assert!(rpc.queries.lock().unwrap().is_empty());
        // Withheld discovery records no checkpoint, so it stays owed.
        let conn = open_readonly_conn_with_timeout(&path, Some(SYNC_DB_BUSY_TIMEOUT)).unwrap();
        assert!(
            !table_exists(&conn).unwrap(),
            "withheld scopes stay incomplete"
        );
        // While lookups are withheld, the account does not hold back a sync.
        assert!(is_ready(&path, WalletNetwork::Main, id).unwrap());
        // Once they are public again, its discovery is owed.
        crate::wallet::db::open_wallet_db_with_timeout(
            &path,
            WalletNetwork::Main,
            SYNC_DB_BUSY_TIMEOUT,
        )
        .unwrap()
        .apply_transparent_policy(TransparentLedgerMode::Public)
        .unwrap();
        assert!(!is_ready(&path, WalletNetwork::Main, id).unwrap());
    }

    #[tokio::test]
    async fn transition_during_discovery_withholds_every_later_request() {
        let (_dir, path, id, mut db, _) = ledger_fixture();
        let mut rpc = FakeRpc {
            histories: Default::default(),
            queries: Default::default(),
            fail_address: None,
            hash: 1,
        };
        // The first request's dispatch lands a transition before the rest of
        // its concurrent batch is polled.
        let _transition = crate::wallet::sync_engine::test_lwd::transition_on_first_dispatch(
            &path,
            WalletNetwork::Main,
        );
        run_with(
            &mut rpc,
            &mut db,
            &path,
            WalletNetwork::Main,
            EnhancementPolicy::current(WalletNetwork::Main),
            BlockHeight::from_u32(2_600_000),
            &|| false,
        )
        .await
        .unwrap();

        assert_eq!(
            rpc.queries.lock().unwrap().len(),
            1,
            "no request is sent after the transition, even within its batch"
        );
        assert_eq!(
            load(&path, id, 0).unwrap().unwrap().0,
            Progress::default(),
            "answers after the transition are not checkpointed"
        );
        assert!(!is_ready(&path, WalletNetwork::Main, id).unwrap());
    }
}
