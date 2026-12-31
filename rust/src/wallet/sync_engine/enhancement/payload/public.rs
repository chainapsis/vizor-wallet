//! Public lightwalletd payload execution for already-routed enhancement work.
//!
//! This module never chooses a route. It receives only
//! `PublicTransactionEnhancementRequest` values from the unified wallet snapshot.

use std::collections::{HashMap, HashSet};
use std::time::{Duration, Instant};

use tonic::{transport::Channel, Code, Status};
use zcash_client_backend::{
    data_api::{
        enhance_pir::EnhancementStore, transparent_ledger::TransparentLedgerRead,
        wallet::decrypt_and_store_transaction, PublicTransactionEnhancementRequest, WalletRead,
        WalletWrite,
    },
    pq_shielded::hybrid_ironwood::{apply_public_transaction, EnhancementError, Network},
    proto::service::{compact_tx_streamer_client::CompactTxStreamerClient, RawTransaction},
};
use zcash_client_sqlite::error::SqliteClientError;
use zcash_primitives::transaction::{Transaction, TxId};
use zcash_protocol::consensus::{BlockHeight, BranchId};

use crate::wallet::{db::with_wallet_db_write_lock, network::WalletNetwork};

use crate::wallet::sync_engine::{
    discovery,
    enhancement::{auxiliary::fees::fill_missing_fee, transport::cancelable},
    SyncError, TransparentLookupGate, WalletDatabase,
};

/// Retrieves routed public payloads over lightwalletd for one sync pass.
///
/// Callers pass only [`PublicTransactionEnhancementRequest`]s taken from the
/// wallet's routed enhancement snapshot; this type never selects work itself.
/// An explicit "txid not recognized" response retires only enhancement work.
/// A failed request or an unusable reply leaves the request durable, skips
/// that transaction for the rest of the pass, and is reported by
/// [`Self::finish`] for [`PublicPayloadRetries`] to hold back. Only a local
/// database failure fails the pass.
#[derive(Default)]
pub(in crate::wallet::sync_engine) struct PublicPayloadExecutor {
    failed: HashSet<TxId>,
    retry: Vec<TxId>,
    local_error: Option<SyncError>,
}

impl PublicPayloadExecutor {
    /// An executor that does not ask `held` in this pass.
    pub(in crate::wallet::sync_engine) fn holding(held: HashSet<TxId>) -> Self {
        Self {
            failed: held,
            ..Self::default()
        }
    }

    fn apply_hybrid(
        &mut self,
        db: &mut WalletDatabase,
        network: WalletNetwork,
        domain: Network,
        id: TxId,
        context: &zcash_client_backend::data_api::enhance_pir::EnhancementContext,
        tx: &Transaction,
    ) -> bool {
        let result = with_wallet_db_write_lock("sync_engine.enhance.ironwood", || {
            apply_public_transaction(&network, domain, db, id, context, tx)
        });
        match result {
            Ok(applied) => applied,
            Err(EnhancementError::Wallet(e)) => {
                self.failed.insert(id);
                self.local_error = Some(SyncError::db(format!("Store Ironwood transaction: {e}")));
                false
            }
            Err(EnhancementError::Mismatch(_)) => {
                self.failed.insert(id);
                self.retry.push(id);
                false
            }
            Err(EnhancementError::Transport(never)) => match never {},
        }
    }

    /// Dispatches each request not already failed in this pass, stopping
    /// before the next dispatch once `should_exit` is set or `gate` withholds
    /// a request. Withheld requests stay queued for a later pass.
    pub(in crate::wallet::sync_engine) async fn run(
        &mut self,
        client: &mut CompactTxStreamerClient<Channel>,
        db: &mut WalletDatabase,
        db_path: &str,
        network: WalletNetwork,
        requests: &[PublicTransactionEnhancementRequest],
        gate: &TransparentLookupGate,
        should_exit: &impl Fn() -> bool,
    ) {
        for (index, request) in requests.iter().enumerate() {
            if should_exit() {
                return;
            }
            let txid = request.txid();
            if self.failed.contains(&txid) {
                continue;
            }
            let txid_str = format!("{txid}");

            // Capture the scanned block before the lookup. A rewind or policy
            // change must leave the request pending, even for a local body.
            let mut context = None;
            let mut withheld = false;
            if let Some(domain) = network.hybrid_domain() {
                match db.public_context(txid) {
                    Ok(Some(c)) => {
                        // Such a payment stays queued without its memo.
                        let mode = discovery::Mode::current(network);
                        withheld = match discovery::withholds_lookup(mode, db_path, txid, &c) {
                            Ok(withheld) => withheld,
                            Err(e) => {
                                self.local_error = Some(e);
                                return;
                            }
                        };
                        context = Some((domain, c)).filter(|(_, c)| c.compact.is_some());
                    }
                    Ok(None) => continue,
                    Err(e) => {
                        self.local_error =
                            Some(SyncError::db(format!("Public transaction context: {e}")));
                        return;
                    }
                }
            }
            if let Some((domain, c)) = &context {
                match db.get_transaction(txid) {
                    Ok(Some(tx)) => {
                        self.apply_hybrid(db, network, *domain, txid, c, &tx);
                        continue;
                    }
                    Ok(None) => (),
                    Err(e) => {
                        self.local_error = Some(SyncError::db(format!("Local transaction: {e}")));
                        return;
                    }
                }
            }

            if withheld {
                continue;
            }

            // GetTransaction discloses the txid, so the gate authorizes each
            // request. A policy read failure withholds too; the work stays
            // durable either way.
            let response = match cancelable(gate.transaction(client, txid), should_exit).await {
                Ok(Some(response)) => response,
                Ok(None) => {
                    log::info!(
                        "sync: transparent policy withholds {} public payload requests",
                        requests.len() - index
                    );
                    return;
                }
                Err(_) if should_exit() => return,
                Err(error) => {
                    log::warn!("sync: withholding public payloads; policy check failed: {error}");
                    return;
                }
            };
            match response {
                Ok(raw) => match decode_enhancement_payload(&raw, txid) {
                    Ok((tx, mined_height)) => {
                        if let Some((domain, c)) = &context {
                            if c.mined.map(|(h, _)| h) != mined_height {
                                self.failed.insert(txid);
                                self.retry.push(txid);
                                continue;
                            }
                            if !self.apply_hybrid(db, network, *domain, txid, c, &tx) {
                                continue;
                            }
                        } else if let Err(e) = with_wallet_db_write_lock(
                            "sync_engine.enhance.decrypt_and_store_transaction",
                            || decrypt_and_store_transaction(&network, db, &tx, mined_height),
                        ) {
                            log::error!("sync: decrypt_and_store_transaction failed: {e}");
                            self.failed.insert(txid);
                            self.local_error.get_or_insert_with(|| {
                                SyncError::db(format!(
                                    "decrypt_and_store_transaction failed for {txid_str}: {e}"
                                ))
                            });
                        }
                        if let Err(e) = fill_missing_fee(client, db_path, &tx, should_exit).await {
                            log::warn!("sync: fee enhancement failed for {txid_str}: {e}");
                        }
                    }
                    Err(e) => {
                        log::warn!(
                            "sync: invalid enhancement payload for {txid_str}; it stays queued: {e}"
                        );
                        self.failed.insert(txid);
                        self.retry.push(txid);
                    }
                },
                Err(e) => match classify_get_transaction_error(&e) {
                    GetTransactionErrorAction::CompleteEnhancementNotFound if context.is_some() => {
                        // The wallet already saw this transaction in a block.
                        self.failed.insert(txid);
                        self.retry.push(txid);
                    }
                    GetTransactionErrorAction::CompleteEnhancementNotFound => {
                        log::warn!("sync: get_transaction did not recognize {txid_str}: {e}");
                        self.failed.insert(txid);
                        // Retiring the request is a completion write: it reads
                        // the generation in its own transaction, so a transition
                        // while the lookup was in flight leaves it retryable.
                        let retired = with_wallet_db_write_lock(
                            "sync_engine.enhance.notify_transaction_enhancement_not_found",
                            || {
                                db.transactionally(|tx| {
                                    if !gate.permits_applied(tx.applied_transparent_policy()?) {
                                        return Ok(false);
                                    }
                                    tx.notify_transaction_enhancement_not_found(txid)?;
                                    Ok::<_, SqliteClientError>(true)
                                })
                            },
                        );
                        if matches!(retired, Ok(false)) {
                            log::info!("sync: transparent policy changed; {txid_str} stays queued");
                            return;
                        }
                        if let Err(e) = retired {
                            log::error!(
                                "sync: notify_transaction_enhancement_not_found failed: {e}"
                            );
                            self.local_error.get_or_insert_with(|| {
                                SyncError::db(format!(
                                    "notify_transaction_enhancement_not_found failed for {txid}: {e}"
                                ))
                            });
                        }
                    }
                    GetTransactionErrorAction::RetryAsNetwork => {
                        log::warn!(
                            "sync: get_transaction failed for {txid_str}; it stays queued: {e}"
                        );
                        self.failed.insert(txid);
                        self.retry.push(txid);
                    }
                },
            }
        }
    }

    /// Returns the transactions to ask again later, or the first local
    /// database failure of this pass.
    pub(in crate::wallet::sync_engine) fn finish(self) -> Result<Vec<TxId>, SyncError> {
        match self.local_error {
            Some(error) => Err(error),
            None => Ok(self.retry),
        }
    }
}

/// Waits before asking a failed public payload again, by its failures in this
/// sync so far; the last wait repeats.
const PUBLIC_PAYLOAD_RETRY_DELAYS: [Duration; 4] = [
    Duration::from_secs(30),
    Duration::from_secs(60),
    Duration::from_secs(120),
    Duration::from_secs(300),
];

/// Public payload requests that failed in this sync, each held back from the
/// checkpoints that follow until its retry time.
///
/// A failed `GetTransaction` used to fail the attempt, and the retry began the
/// sync again from the chain tip; a request that timed out cost its 20-second
/// deadline and the restart, about 30 seconds of scanning. The request stays
/// durable either way, so the scan goes on and a later checkpoint asks again.
/// Holding it back keeps a transaction that keeps failing from costing every
/// batch its deadline. A sync that ends with requests held leaves them queued
/// for the next sync, as private payload work is.
#[derive(Default)]
pub(in crate::wallet::sync_engine) struct PublicPayloadRetries {
    held: HashMap<TxId, HeldRequest>,
}

#[derive(Debug, Clone, Copy)]
struct HeldRequest {
    failures: usize,
    until: Instant,
}

impl PublicPayloadRetries {
    /// The transactions not to ask at `now`.
    pub(in crate::wallet::sync_engine) fn held(&self, now: Instant) -> HashSet<TxId> {
        self.held
            .iter()
            .filter(|(_, held)| held.until > now)
            .map(|(txid, _)| *txid)
            .collect()
    }

    /// Holds back each of `failed` until its next retry time.
    pub(in crate::wallet::sync_engine) fn record_failures(
        &mut self,
        failed: Vec<TxId>,
        now: Instant,
    ) {
        for txid in failed {
            let held = self.held.entry(txid).or_insert(HeldRequest {
                failures: 0,
                until: now,
            });
            let delay = PUBLIC_PAYLOAD_RETRY_DELAYS
                [held.failures.min(PUBLIC_PAYLOAD_RETRY_DELAYS.len() - 1)];
            held.failures += 1;
            held.until = now + delay;
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(in crate::wallet::sync_engine::enhancement) enum GetTransactionErrorAction {
    CompleteEnhancementNotFound,
    RetryAsNetwork,
}

pub(in crate::wallet::sync_engine::enhancement) fn classify_get_transaction_error(
    status: &Status,
) -> GetTransactionErrorAction {
    match status.code() {
        Code::NotFound => GetTransactionErrorAction::CompleteEnhancementNotFound,
        _ => GetTransactionErrorAction::RetryAsNetwork,
    }
}

pub(in crate::wallet::sync_engine::enhancement) fn mined_height_from_raw_height(
    raw_height: u64,
) -> Result<Option<BlockHeight>, SyncError> {
    match raw_height {
        0 | u64::MAX => Ok(None),
        h if h <= u32::MAX as u64 => Ok(Some(BlockHeight::from_u32(h as u32))),
        h => Err(SyncError::parse(format!(
            "raw transaction height out of range: {h}"
        ))),
    }
}

pub(in crate::wallet::sync_engine) fn decode_enhancement_payload(
    raw: &RawTransaction,
    expected_txid: TxId,
) -> Result<(Transaction, Option<BlockHeight>), SyncError> {
    let mined_height = mined_height_from_raw_height(raw.height)?;
    let tx =
        zcash_client_backend::data_api::read_history_transaction(&raw.data[..], BranchId::Sapling)
            .map_err(|e| SyncError::parse(format!("enhancement transaction: {e}")))?;
    if tx.txid() != expected_txid {
        return Err(SyncError::parse("enhancement transaction ID mismatch"));
    }
    Ok((tx, mined_height))
}
