//! Unified scheduler for payload work already routed by the wallet.
//!
//! A bounded pass handles private work first, rereads the atomic routing
//! snapshot, and dispatches only explicitly public requests to lightwalletd.

use std::collections::HashSet;

use tonic::transport::Channel;
use zakura_pir_client::enhance::transport;
use zakura_pir_client::enhance::wallet::{Acceptance, PreparedWork};
use zakura_pir_client::enhance::{ClientResourceLimits, Manifest};
use zcash_client_backend::{
    data_api::{
        enhance_pir::{
            EnhancePirRead, EnhancePirRequest, EnhancePirStoreResult, EnhancePirWork,
            EnhancePirWrite, IronwoodEnhanceDiscoveryRequest, IronwoodEnhanceDiscoveryResult,
            TransactionEnhancementWork,
        },
        PublicTransactionEnhancementRequest,
    },
    proto::service::compact_tx_streamer_client::CompactTxStreamerClient,
};
use zcash_primitives::transaction::TxId;

use crate::wallet::{db::with_wallet_db_write_lock, network::WalletNetwork};

use super::{
    super::{
        super::{
            block_source::MemoryBlockSource, SyncError, TransparentLookupGate, WalletDatabase,
        },
        transport::await_request_with_cancel,
    },
    private::{
        random_rediscovery_offset, rediscovery_cover_range, EnhancePirRunError,
        RoutedPayloadEnhancement,
    },
    public::PublicPayloadExecutor,
};

pub(super) const MAX_LOGICAL_ROWS: u64 = 65_536;

/// One routed enhancement snapshot, split by transport.
#[derive(Debug, Default, PartialEq, Eq)]
pub(in crate::wallet::sync_engine) struct RoutedWork {
    pub(super) public: Vec<PublicTransactionEnhancementRequest>,
    pub(super) private: Vec<EnhancePirWork>,
}

impl RoutedWork {
    fn new(work: impl IntoIterator<Item = TransactionEnhancementWork>) -> Self {
        let mut routed = Self::default();
        for work in work {
            match work {
                TransactionEnhancementWork::Public(request) => routed.public.push(request),
                TransactionEnhancementWork::Private(work) => routed.private.push(work),
            }
        }
        routed
    }

    pub(super) fn prepared(&self) -> PreparedWork {
        PreparedWork::new(self.private.iter().copied())
    }

    /// The work this drain may ask. Private work that failed on content, or
    /// that a reply created, at the current chain tip at `db_path` is left
    /// out: it waits for the next block. With a `snapshot`, so is private
    /// work that did not exist when the drain point began: whether more
    /// work follows never depends on a reply.
    pub(super) fn askable(
        mut self,
        db_path: &str,
        snapshot: Option<&super::super::content_failures::PrivateWork>,
    ) -> Self {
        self.private.retain(|work| {
            super::super::content_failures::may_ask(db_path, work)
                && snapshot.is_none_or(|snapshot| snapshot.contains(work))
        });
        self
    }

    fn is_empty(&self) -> bool {
        self.public.is_empty() && self.private.is_empty()
    }
}

/// Storage boundary for recovery scheduling. The production adapter retains
/// wallet anchor validation, record authentication, and serialized writes.
pub(in crate::wallet::sync_engine) trait RecoveryWallet {
    /// Reads the wallet's single routed snapshot; never a second routing source.
    fn work(&self) -> Result<RoutedWork, EnhancePirRunError>;
    fn accept(
        &self,
        network: WalletNetwork,
        manifest: &Manifest,
    ) -> Result<Acceptance, EnhancePirRunError>;
    fn apply(
        &mut self,
        request: EnhancePirRequest,
        record: &zakura_pir_client::enhance::EnhanceRecord,
    ) -> Result<EnhancePirStoreResult, EnhancePirRunError>;
    /// Counts one content failure for `requests`, every request of one
    /// transaction in one row whose reply arrived but did not decode. The
    /// wallet stops querying a position after three such failures or
    /// rejections in the open wallet session. Never called for a request
    /// failure (an HTTP refusal, a transport error, a timeout).
    fn record_unreadable(
        &mut self,
        requests: &[EnhancePirRequest],
    ) -> Result<(), EnhancePirRunError>;
}

impl RecoveryWallet for WalletDatabase {
    fn work(&self) -> Result<RoutedWork, EnhancePirRunError> {
        Ok(RoutedWork::new(
            self.transaction_enhancement_work()
                .map_err(|e| SyncError::db(e.to_string()))?,
        ))
    }
    fn accept(
        &self,
        network: WalletNetwork,
        manifest: &Manifest,
    ) -> Result<Acceptance, EnhancePirRunError> {
        Ok(zakura_pir_client::enhance::wallet::acceptance(
            self,
            manifest,
            &network,
            ClientResourceLimits::new(MAX_LOGICAL_ROWS),
        )
        .map_err(|e| SyncError::db(e.to_string()))??)
    }
    fn apply(
        &mut self,
        request: EnhancePirRequest,
        record: &zakura_pir_client::enhance::EnhanceRecord,
    ) -> Result<EnhancePirStoreResult, EnhancePirRunError> {
        Ok(with_wallet_db_write_lock("enhance_pir.apply", || {
            self.apply_ironwood_enhance_record(request, record)
        })
        .map_err(|e| SyncError::db(e.to_string()))?)
    }
    fn record_unreadable(
        &mut self,
        requests: &[EnhancePirRequest],
    ) -> Result<(), EnhancePirRunError> {
        Ok(with_wallet_db_write_lock("enhance_pir.unreadable", || {
            self.record_ironwood_enhance_unreadable(requests)
        })
        .map_err(|e| SyncError::db(e.to_string()))?)
    }
}

/// Work outside Enhance PIR that a routed pass dispatches. Production uses
/// lightwalletd; scheduler tests substitute a recording fake.
pub(in crate::wallet::sync_engine) trait EnhancementEffects<W> {
    /// Obtains the compact block for `request` and applies reconstruction.
    async fn rediscover(
        &mut self,
        db: &mut W,
        request: IronwoodEnhanceDiscoveryRequest,
        should_exit: &impl Fn() -> bool,
    ) -> Result<(), EnhancePirRunError>;

    /// Retrieves routed public payloads. Failures are retained for the caller;
    /// they never change routing.
    async fn public(
        &mut self,
        db: &mut W,
        requests: &[PublicTransactionEnhancementRequest],
        should_exit: &impl Fn() -> bool,
    );
}

/// Production effects: cached or downloaded compact blocks and lightwalletd payloads.
pub(in crate::wallet::sync_engine) struct ProductionEnhancementEffects<'a> {
    network: WalletNetwork,
    db_path: &'a str,
    lwd: &'a mut CompactTxStreamerClient<Channel>,
    cached: Option<&'a MemoryBlockSource>,
    gate: TransparentLookupGate,
    public: PublicPayloadExecutor,
}

impl<'a> ProductionEnhancementEffects<'a> {
    pub(in crate::wallet::sync_engine) fn new(
        network: WalletNetwork,
        db_path: &'a str,
        lwd: &'a mut CompactTxStreamerClient<Channel>,
        cached: Option<&'a MemoryBlockSource>,
        gate: TransparentLookupGate,
        held_public: HashSet<TxId>,
    ) -> Self {
        Self {
            network,
            db_path,
            lwd,
            cached,
            gate,
            public: PublicPayloadExecutor::holding(held_public),
        }
    }

    /// Returns the public payloads to ask again later, or the first local
    /// database failure from this run.
    pub(in crate::wallet::sync_engine) fn finish(self) -> Result<Vec<TxId>, SyncError> {
        self.public.finish()
    }
}

impl EnhancementEffects<WalletDatabase> for ProductionEnhancementEffects<'_> {
    async fn rediscover(
        &mut self,
        db: &mut WalletDatabase,
        request: IronwoodEnhanceDiscoveryRequest,
        should_exit: &impl Fn() -> bool,
    ) -> Result<(), EnhancePirRunError> {
        let block = if let Some(block) = self
            .cached
            .and_then(|source| source.block_at(request.height))
        {
            block
        } else {
            // Fetch a cover range rather than one isolated block, with the target
            // at a random position so the range does not reveal its height.
            // Near the known tip the window is truncated there.
            let tip = zcash_client_backend::data_api::WalletRead::chain_height(&*db)
                .map_err(|e| SyncError::db(format!("chain_height: {e}")))?;
            let (start, end) = rediscovery_cover_range(
                self.network,
                request.height,
                tip,
                random_rediscovery_offset,
            );
            let downloaded = await_request_with_cancel(
                crate::wallet::sync_engine::lwd::download_blocks(
                    self.lwd,
                    start,
                    end,
                    self.network,
                    crate::wallet::sync_engine::discovery::Mode::current(self.network).scans(),
                ),
                should_exit,
                "rediscovery download timed out",
            )
            .await?;
            downloaded
                .block_at(request.height)
                .ok_or_else(|| SyncError::parse("rediscovery block missing"))?
        };
        if should_exit() {
            return Err(EnhancePirRunError::ExitRequested);
        }
        let result = with_wallet_db_write_lock("enhance_pir.rediscover", || {
            db.rebuild_ironwood_enhancement(request, &block)
        })
        .map_err(|e| SyncError::db(e.to_string()))?;
        if matches!(result, IronwoodEnhanceDiscoveryResult::Rejected) {
            return Err(SyncError::parse("rediscovery block rejected").into());
        }
        Ok(())
    }

    async fn public(
        &mut self,
        db: &mut WalletDatabase,
        requests: &[PublicTransactionEnhancementRequest],
        should_exit: &impl Fn() -> bool,
    ) {
        // Durable routing already withholds public work under a private policy;
        // the gate re-checks the captured generation before each request so a
        // transition made by another connection cannot release work routed
        // before it.
        self.public
            .run(
                self.lwd,
                db,
                self.db_path,
                self.network,
                requests,
                &self.gate,
                should_exit,
            )
            .await;
    }
}

impl RoutedPayloadEnhancement {
    /// Services one routed snapshot in one pass: rediscovery, private
    /// queries, a reread, then routed public payloads. Work the pass unlocks
    /// (a record that moves a transaction to the other route aside) waits for
    /// the next drain point: whether another private round runs now must not
    /// depend on what the replies said. Private failures defer PIR for this
    /// sync session and never dispatch public work; a local database failure
    /// is returned instead of deferred. Only a routed public request reaches
    /// lightwalletd. Cancellation stops before the next dispatch.
    pub(in crate::wallet::sync_engine) async fn run<W: RecoveryWallet, E: EnhancementEffects<W>>(
        &mut self,
        db: &mut W,
        route: &impl transport::Transport,
        effects: &mut E,
        should_exit: &impl Fn() -> bool,
    ) -> Result<(), EnhancePirRunError> {
        if should_exit() {
            return Err(EnhancePirRunError::ExitRequested);
        }
        let work = db.work()?.askable(&self.db_path, self.snapshot.as_ref());
        if work.is_empty() {
            return Ok(());
        }
        if self.private_work_enabled() && !work.private.is_empty() {
            match self
                .run_private(db, route, effects, &work, should_exit)
                .await
            {
                Ok(()) => {}
                Err(EnhancePirRunError::ExitRequested) => {
                    return Err(EnhancePirRunError::ExitRequested)
                }
                // A local database failure is not a service outage: the
                // sync must fail rather than report success with recovered
                // details left unpersisted.
                Err(error @ EnhancePirRunError::Failed(SyncError::Db(_))) => return Err(error),
                Err(error) => self.defer_after(error),
            }
        }
        // Applying a record can atomically move a transaction to LWD, and
        // rediscovery can resolve a mixed shape; dispatch that in this pass.
        let routed = db.work()?;
        if should_exit() {
            return Err(EnhancePirRunError::ExitRequested);
        }
        if !routed.public.is_empty() {
            effects.public(db, &routed.public, should_exit).await;
        }
        if should_exit() {
            return Err(EnhancePirRunError::ExitRequested);
        }
        Ok(())
    }
}
