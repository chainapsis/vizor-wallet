//! Transaction-status source policy.
//!
//! A reader selects exactly one source for its lifetime. When private Status
//! PIR is selected, initialization or observation failure is inconclusive and
//! must not fall back to a public transaction-ID request. It also never fails
//! the sync, except for the explicit coverage feedback gate and a local wallet
//! database failure (`StatusError::LocalStorage`): other work stays
//! durable and private status is skipped for the rest of the session, so a
//! lagging or unreachable service cannot stall scanning.

mod private;
mod public;
mod store;

use std::collections::HashSet;

use crate::wallet::{
    network::WalletNetwork,
    sync_engine::{SyncError, TransparentLookupGate, WalletDatabase},
};
use zakura_pir_client::status::policy::{
    DisabledSource, StatusError, StatusMode, StatusObservation, StatusReader, StatusRequest,
    StatusSource,
};
use zcash_client_backend::data_api::{status::TransactionStatusWork, WalletRead};
use zcash_primitives::transaction::TxId;

pub(crate) use private::PrivateStatusSource;
#[cfg(test)]
pub(crate) use public::gated;
pub(crate) use public::lightwalletd_source;
#[cfg(test)]
pub(super) use store::persist_status_observation;

/// Both sources are lazy. The work variant is the only dispatch authority; there is no
/// fallback and no second policy decision when servicing a snapshot.
pub(crate) struct RoutedStatusReader<P: StatusSource, R: StatusSource> {
    public: StatusReader<P, DisabledSource>,
    private: StatusReader<DisabledSource, R>,
}
impl<P: StatusSource, R: StatusSource> RoutedStatusReader<P, R> {
    pub(crate) fn new(public: P, private: R) -> Self {
        Self {
            public: StatusReader::new(StatusMode::PublicLightwalletd, public, DisabledSource),
            private: StatusReader::new(StatusMode::PrivatePir, DisabledSource, private),
        }
    }
    pub(crate) async fn observe(
        &mut self,
        work: TransactionStatusWork,
        required_through: Option<u32>,
    ) -> Result<StatusObservation, StatusError> {
        match work {
            TransactionStatusWork::Public(request) => {
                self.public
                    .observe(StatusRequest {
                        txid: request.txid(),
                        coverage: Default::default(),
                    })
                    .await
            }
            TransactionStatusWork::Private(request) => {
                self.private
                    .observe(StatusRequest {
                        txid: request.txid(),
                        coverage: zakura_pir_client::status::LocalCoverageContext {
                            earliest_possible_inclusion: request
                                .earliest_possible_inclusion()
                                .map(u32::from),
                            required_through,
                        },
                    })
                    .await
            }
        }
    }
}

pub(crate) fn reader<'a, F, P>(
    db_path: &'a str,
    network: WalletNetwork,
    should_exit: &'a F,
    public_source: P,
) -> RoutedStatusReader<P, PrivateStatusSource<'a, F>>
where
    F: Fn() -> bool + Sync,
    P: StatusSource,
{
    RoutedStatusReader::new(
        public_source,
        PrivateStatusSource::new(db_path, network, should_exit),
    )
}

/// Blocks past a transaction's expiry during which a missing private status
/// record is still waited for: the depth the library keeps expired status
/// work eligible for (`PRUNING_DEPTH`).
const EXPIRY_GRACE_BLOCKS: u32 = 100;

/// Whether a private status record that is missing now can still appear or be
/// proven absent: the wallet recorded when it built the transaction, and its
/// expiry is at most [`EXPIRY_GRACE_BLOCKS`] behind `tip`. Decided from the
/// wallet's own data only, so the service's reply cannot choose the outcome.
/// Imported transactions and those without an expiry keep the feedback gate,
/// as does status work the library revives after a rewind once it is this
/// old, which would otherwise be asked at every block.
fn coverage_may_arrive(
    db: &WalletDatabase,
    work: &TransactionStatusWork,
    tip: Option<u32>,
) -> bool {
    let TransactionStatusWork::Private(request) = work else {
        return false;
    };
    let (Some(_), Some(tip)) = (request.earliest_possible_inclusion(), tip) else {
        return false;
    };
    // Stored bytes the library cannot parse leave the expiry unknown, which
    // keeps the gate.
    let expiry = db
        .get_transaction(request.txid())
        .ok()
        .flatten()
        .map_or(0, |tx| u32::from(tx.expiry_height()));
    expiry > 0 && tip < expiry.saturating_add(EXPIRY_GRACE_BLOCKS)
}

fn is_private(work: &TransactionStatusWork) -> bool {
    matches!(work, TransactionStatusWork::Private(_))
}

pub(super) async fn run_requests<P, R>(
    reader: &mut RoutedStatusReader<P, R>,
    db: &mut WalletDatabase,
    work: &[TransactionStatusWork],
    gate: &TransparentLookupGate,
    attempted: &mut HashSet<TxId>,
    private_failed: &mut bool,
    db_path: &str,
    ready: &mut HashSet<Vec<u8>>,
    should_exit: &impl Fn() -> bool,
) -> Result<bool, SyncError>
where
    P: StatusSource,
    R: StatusSource,
{
    // Public status discloses the txid; private work is unaffected. The public
    // source is gated per observation, and persistence re-reads the generation
    // in its own transaction. Withheld public work stays durable.
    let mut public_allowed = work.iter().any(|work| !is_private(work)) && gate.permits()?;
    let pending: Vec<_> = work
        .iter()
        .copied()
        .filter(|work| !attempted.contains(&work.txid()))
        .filter(|work| !(*private_failed && is_private(work)))
        // A private txid answered at this tip, or created by a reply here,
        // waits for the next block, whatever the reply said.
        .filter(|work| {
            !is_private(work) || super::content_failures::may_ask_status(db_path, &work.txid())
        })
        .filter(|work| public_allowed || is_private(work))
        .collect();
    let actionable = !pending.is_empty();
    // set_transaction_status evaluates absence against this database's advertised chain tip.
    let required_through = db
        .chain_height()
        .map_err(|e| SyncError::db(e.to_string()))?
        .map(u32::from);
    let decision_hash = match required_through {
        Some(height) => db
            .get_block_hash(zcash_protocol::consensus::BlockHeight::from_u32(height))
            .map_err(|e| SyncError::db(e.to_string()))?,
        None => None,
    };
    for work in pending {
        if *private_failed && is_private(&work) {
            continue;
        }
        if should_exit() {
            return Ok(actionable);
        }
        if !is_private(&work) && !public_allowed {
            continue;
        }
        let txid = work.txid();
        attempted.insert(txid);
        let observation = match reader.observe(work, required_through).await {
            Ok(observation) => {
                if is_private(&work) {
                    super::content_failures::status_answered(db_path, txid);
                }
                observation.into()
            }
            Err(StatusError::CoverageIncomplete) if is_private(&work) => {
                // A row without this txid's record is a reply about it, so
                // the txid waits for the next block like any other answer.
                // The sync then fails without retrying at this tip (see
                // `SyncError::recovery_strategy`).
                super::content_failures::status_answered(db_path, txid);
                // A transaction this wallet built is normally absent until it
                // is mined (a ZIP 320 payment round is one on every TEX
                // send), so it is asked again at the next block.
                if coverage_may_arrive(db, &work, required_through) {
                    log::warn!(
                        "private status has no record of a transaction this wallet created; \
                         asking again at the next block"
                    );
                    continue;
                }
                // Other GetStatus work is expected to be highly unlikely in
                // private mode. Fail visibly so this feedback gate detects
                // real occurrences; if users encounter it, we will design the
                // complete negative-coverage recovery instead of silently
                // weakening privacy.
                return Err(SyncError::PrivateStatusCoverageIncomplete);
            }
            // The gated public source reports a withheld observation as
            // `Cancelled`; the rest of the public work is withheld too.
            Err(StatusError::Cancelled) if !is_private(&work) && !gate.permits()? => {
                attempted.remove(&txid);
                public_allowed = false;
                continue;
            }
            Err(StatusError::Cancelled) => return Ok(actionable),
            // The wallet's own database could not be read. That is not a
            // service outage, so it fails the sync rather than being deferred.
            Err(StatusError::LocalStorage) => {
                return Err(SyncError::db(
                    "transaction status: local wallet database read failed",
                ));
            }
            // The private source reserves Malformed for a row decode error
            // after accepting the manifest, setup and query envelope. Such a
            // service could aim it at chosen rows. The work stays durable
            // for a later sync, and the other txids are still asked, so
            // nothing else in the sync changes.
            Err(StatusError::Malformed) if is_private(&work) => {
                super::content_failures::status_answered(db_path, txid);
                log::warn!(
                    "private status reply did not decode; the transaction waits for a later sync"
                );
                continue;
            }
            Err(error) if is_private(&work) => {
                // Inconclusive: keep the work and stop querying the private
                // service for this session. Never a public fallback.
                log::warn!(
                    "private status observation failed; deferring for this session: {error}"
                );
                *private_failed = true;
                continue;
            }
            Err(error) => return Err(SyncError::net(error.to_string())),
        };
        if should_exit() {
            return Ok(actionable);
        }
        if store::persist_work_observation(
            db,
            db_path,
            work,
            observation,
            required_through,
            decision_hash,
            gate,
        )? {
            ready.insert(txid.as_ref().to_vec());
        }
    }
    Ok(actionable)
}
