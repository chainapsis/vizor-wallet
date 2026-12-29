//! One reserved key switch or payment, from its notes to a stored transaction.

use std::{
    cell::Cell,
    future::{poll_fn, Future},
    pin::pin,
    sync::Arc,
    thread::sleep,
    time::{Duration, Instant},
};

use secrecy::{ExposeSecret, SecretVec};
use tokio::runtime::Handle;
use tonic::transport::Channel;
use zakura_pir_client::recovery_witness::{
    ztreamer::{compact_preparation, Error as TreeError, Preparation, RootTrust, Ztreamer},
    TreeState,
};
use zakura_pq_keys::{PqKeyIndex, PqKeyPolicy, SeedPqSigner};
use zcash_client_backend::{
    data_api::{Account as _, OutputLockStore, WalletRead},
    pq_shielded::{prepare, Approval, Error, Proposal, SpendingKeys, Unsigned, ViewingKeys},
    pq_transparent::{export_pq_receivers, PqTransparentReceiver},
    recovery::{zakura_recovery_tree::Pool, RecoveryTreeRead},
    wallet::{LockOwner, OutputRef},
};
use zcash_client_sqlite::AccountUuid;
use zcash_protocol::{
    consensus::{BlockHeight, NetworkUpgrade, Parameters},
    PoolType, TxId,
};

use super::super::{
    finish_stored_proposal,
    hardware_authority::CATCH_UP_WAIT,
    open_wallet_db, open_wallet_db_for_read, proposal_locks, reserve_proposal_inputs,
    send::{
        broadcast_created_transactions, ensure_send_outside_upgrade_edge, live_context,
        send_proposal_lock_expiry, ExecuteProposalResult,
    },
    stored_proposal_lock, WalletDatabase, PROPOSAL_STORE,
};
#[cfg(feature = "bonsai-regtest")]
use super::shield::{Keys, Reviewed};
use super::{ironwood, keystone, message, sapling::Withdrawal, MUST_SYNC};
use crate::wallet::{
    db::{
        open_existing_wallet_db_with_timeout, open_wallet_db_readonly_with_timeout,
        with_wallet_db_write_lock, writers_waiting, READ_DB_BUSY_TIMEOUT, WALLET_DB_BUSY_TIMEOUT,
    },
    failure::WalletFailure,
    network::WalletNetwork,
    pir_config::selected_server_base,
    sync_engine::{enhancement::RecoveryTransport, open_lwd_transport},
};

/// How often work on a note tree runs when a new block or another writer gets in its way.
/// A server that is behind the wallet, or ahead of it, has [`CATCH_UP_WAIT`] instead.
pub(super) const TREE_ATTEMPTS: u32 = 5;

/// The longest that a tree update waits for other writers before one of its own writes.
const STEP_ASIDE_MAX: Duration = Duration::from_millis(250);

/// A transaction whose notes or coins are reserved.
#[derive(Clone)]
pub(in super::super) struct Transfer {
    pub(super) account: AccountUuid,
    pub(super) network: WalletNetwork,
    pub(super) send_flow_id: String,
    pub(super) target_height: BlockHeight,
    what: What,
    /// Built for a Keystone, whose reply finishes it.
    unsigned: Option<Arc<Unsigned<AccountUuid>>>,
    pub(super) confirm_public: Option<ironwood::Prompt>,
}

/// What a [`Transfer`] does, as the user reviewed it.
#[derive(Clone)]
pub(super) enum What {
    /// A key switch, or a payment from the new keys.
    Library(Proposal<AccountUuid>),
    /// A withdrawal from Sapling.
    Withdraw(Withdrawal),
    /// A move of coins to the shielded balance.
    #[cfg(feature = "bonsai-regtest")]
    Shield(Reviewed),
}

impl Transfer {
    /// A transaction for a block at `target_height`.
    pub(super) fn new(
        account: AccountUuid,
        network: WalletNetwork,
        send_flow_id: &str,
        target_height: BlockHeight,
        what: What,
    ) -> Self {
        Self {
            account,
            network,
            send_flow_id: send_flow_id.to_owned(),
            target_height,
            what,
            unsigned: None,
            confirm_public: None,
        }
    }

    fn inputs(&self) -> Vec<OutputRef> {
        match &self.what {
            What::Library(proposal) => (proposal.terms().inputs().iter())
                .map(|(note, _)| {
                    let pool = PoolType::Shielded(note.protocol());
                    OutputRef::new(*note.txid(), pool, note.output_index().into())
                })
                .collect(),
            What::Withdraw(withdrawal) => withdrawal.inputs.clone(),
            #[cfg(feature = "bonsai-regtest")]
            What::Shield(reviewed) => reviewed.shielding.coins.locks.clone(),
        }
    }

    /// Reserves its notes and stores it for [`Self::execute`] or [`sign_request`]. The caller
    /// holds the wallet write lock.
    pub(super) fn reserve(mut self, db: &mut WalletDatabase, db_path: &str) -> Result<u64, String> {
        ensure_send_outside_upgrade_edge(&self.network, self.target_height)?;
        let expiry = send_proposal_lock_expiry(&self.network, self.target_height);
        let (inputs, flow) = (self.inputs(), &self.send_flow_id);
        let (id, owner) = reserve_proposal_inputs(db, db_path, self.network, inputs, expiry, flow)?;
        if let What::Library(proposal) = self.what {
            self.what = What::Library(proposal.locked_by(owner));
        }
        let mut store = PROPOSAL_STORE
            .lock()
            .map_err(|e| format!("Lock proposal store: {e}"))?;
        store.transfers.insert(id, self);
        Ok(id)
    }

    /// Checks that `id` still reserves the notes, and extends that to `expiry`. Returns their
    /// owner. The caller holds the wallet write lock.
    pub(super) fn keep_reserved(
        &self,
        db: &mut WalletDatabase,
        db_path: &str,
        id: u64,
        expiry: BlockHeight,
    ) -> Result<LockOwner, String> {
        let lock = stored_proposal_lock(id, &self.send_flow_id)?;
        if lock.db_path != db_path {
            return Err("The reserved notes changed. Start again.".into());
        }
        let inputs = self.inputs();
        // Quantum-Safe coins have no locks.
        if !inputs.is_empty() {
            db.lock_outputs(&inputs, lock.owner, expiry)
                .map_err(|e| format!("Keep the notes reserved: {e:?}"))?;
            proposal_locks::update_expiry(db_path, lock.owner, expiry)?;
        }
        Ok(lock.owner)
    }
}

/// Runs `step` until the wallet has no block left to scan, for at most [`CATCH_UP_WAIT`]. Every
/// new block takes a moment. Runs on a thread that may block.
pub(super) fn once_scanned<T>(mut step: impl FnMut() -> Result<T, String>) -> Result<T, String> {
    let start = Instant::now();
    loop {
        match step() {
            Err(error) if error == MUST_SYNC && start.elapsed() < CATCH_UP_WAIT => {
                sleep(Duration::from_secs(1));
            }
            done => return done,
        }
    }
}

// A new tip does not extend a frozen pool. Remember only the public closure
// hash, never which notes were seen. A newly discovered note without its
// leaf, or a different closure block after a rewind, needs another pass.
// This is a scheduling hint only. Spending never consults it.
static PREPARED_ORCHARD: std::sync::Mutex<Option<[u8; 32]>> = std::sync::Mutex::new(None);
static PREPARED_SAPLING: std::sync::Mutex<Option<[u8; 32]>> = std::sync::Mutex::new(None);

/// Prepare paths without opening a proposal or loading signing material. The
/// actual spend still authenticates the frozen tree against its current tip.
pub(crate) async fn prepare_note_recovery(
    db_path: &str,
    network: WalletNetwork,
    lightwalletd_url: &str,
    crossing: &str,
    report: impl Fn(u32) + Sync,
) -> Result<(), String> {
    let (pool, prepared) = if crossing == super::MIGRATION {
        (Pool::Orchard, &PREPARED_ORCHARD)
    } else {
        super::super::pool_migration::PoolCrossing::parse(crossing)?;
        (Pool::Sapling, &PREPARED_SAPLING)
    };
    proposal_locks::require_active_session()?;
    let db = open_wallet_db_readonly_with_timeout(db_path, network, READ_DB_BUSY_TIMEOUT)?;
    let Some(target) = compact_preparation(&network, &db, pool).map_err(|e| e.to_string())? else {
        return Ok(());
    };
    let cached = *prepared.lock().unwrap_or_else(|e| e.into_inner());
    if let (Preparation::Frozen(last), Some(hash)) = (target, cached) {
        let closure = db.get_block_hash(last.into()).map_err(|e| e.to_string())?;
        if closure.is_some_and(|block| block.0 == hash)
            && db
                .recovery_notes(pool)
                .map_err(|e| e.to_string())?
                .iter()
                .all(|note| note.leaf.is_some())
        {
            return Ok(());
        }
    }
    drop(db);
    let channel = open_lwd_transport(lightwalletd_url)
        .await
        .map_err(|e| e.to_string())?;
    let mut db = with_wallet_db_write_lock("key_switch.recovery", || {
        open_existing_wallet_db_with_timeout(db_path, network, WALLET_DB_BUSY_TIMEOUT)
    })?;
    let trees = Trees::new(network, channel);
    // Count work across ranges. A single range can end before other sections
    // have even started, so a percentage of that range would be misleading.
    let count = std::sync::atomic::AtomicU32::new(0);
    let progress = |p: zcash_client_backend::recovery::RecoveryProgress| {
        let n = count.fetch_add(1, std::sync::atomic::Ordering::Relaxed) + 1;
        if n % 100 == 0 || p.height == p.end {
            report(n);
        }
    };
    let server = trees.server.with_progress(&progress);
    let tree = write_between_waits(async {
        match target {
            Preparation::ScannedTip => server.update_compact(&network, &mut db, pool).await,
            Preparation::Frozen(last) => {
                server
                    .update_compact_frozen(&network, &mut db, pool, last)
                    .await
            }
        }
    })
    .await
    .map_err(|e| e.to_string())?;
    let tree = tree.ok_or("The note tree is empty")?;
    *prepared.lock().unwrap_or_else(|e| e.into_inner()) = match target {
        Preparation::Frozen(_) => Some(tree.block_hash),
        Preparation::ScannedTip => None,
    };
    Ok(())
}

/// The rehashed note trees, whose roots NU9 proofs refer to, as the server has them.
pub(super) struct Trees<'a> {
    network: WalletNetwork,
    name: &'static str,
    recovery: ironwood::Recovery,
    server: Ztreamer<'a>,
    channel: Channel,
    /// Since when the server and the wallet don't have the same newest block.
    apart_since: Cell<Option<tokio::time::Instant>>,
}

impl Trees<'_> {
    /// The trees of the server at `channel`.
    pub(super) fn new(network: WalletNetwork, channel: Channel) -> Self {
        let name = match network {
            WalletNetwork::Main => "Mainnet",
            WalletNetwork::Test => "Testnet",
            WalletNetwork::Regtest => "Regtest",
        };
        Self {
            network,
            name,
            recovery: ironwood::recovery(network, selected_server_base()),
            server: Ztreamer::new(channel.clone(), name, RootTrust::TrustedEndpoint),
            channel,
            apart_since: Cell::new(None),
        }
    }

    /// Waits a second for the server and the wallet to have the same newest block, or returns
    /// false if they have been apart for [`CATCH_UP_WAIT`]. Right after a block, the servers
    /// take some seconds to publish its trees, and the wallet to scan it.
    async fn wait_for_block(&self) -> bool {
        let since = (self.apart_since.get()).unwrap_or_else(tokio::time::Instant::now);
        self.apart_since.set(Some(since));
        let waits = since.elapsed() < CATCH_UP_WAIT;
        if waits {
            tokio::time::sleep(Duration::from_secs(1)).await;
        }
        waits
    }

    /// The newest anchor of the Ironwood tree, once the wallet has the paths of its notes to it.
    fn with_paths(
        &self,
        db: &mut WalletDatabase,
        prompt: Option<&ironwood::Prompt>,
    ) -> Result<TreeState, String> {
        Handle::current().block_on(self.update(db, Pool::Ironwood, prompt))
    }

    /// The newest anchor of `pool`'s tree, once the wallet's part of it is up to date. The
    /// Sapling and Orchard trees stopped growing at NU9. Runs on a thread that may block.
    pub(super) fn newest(&self, db: &mut WalletDatabase, pool: Pool) -> Result<TreeState, String> {
        if pool == Pool::Ironwood && self.recovery != ironwood::Recovery::Compact {
            return Handle::current().block_on(async {
                loop {
                    match ironwood::output_anchor(db, self.channel.clone(), self.name).await {
                        Ok(anchor) => {
                            self.apart_since.set(None);
                            return Ok(anchor);
                        }
                        Err(TreeError::Behind) if self.wait_for_block().await => {}
                        Err(error) => return Err(format!("Read Ironwood root: {error}")),
                    }
                }
            });
        }
        Handle::current().block_on(self.update(db, pool, None))
    }

    /// Updates the wallet's part of `pool`'s tree. Other writers can go first while this
    /// downloads. Each write checks what it extends, so an update that met a new block or
    /// another writer can start again.
    async fn update(
        &self,
        db: &mut WalletDatabase,
        pool: Pool,
        prompt: Option<&ironwood::Prompt>,
    ) -> Result<TreeState, String> {
        let last_frozen_block = self
            .network
            .activation_height(NetworkUpgrade::Nu9)
            .map(|height| u32::from(height) - 1)
            .ok_or("The network has no NU9")?;
        let mut attempt = 1;
        let mut recovery = if pool == Pool::Ironwood {
            &self.recovery
        } else {
            &ironwood::Recovery::Compact
        };
        loop {
            // Never hold the wallet write lock while a person considers the warning.
            if *recovery == ironwood::Recovery::Unavailable {
                proposal_locks::require_active_session()?;
                ironwood::require_consent(prompt).await?;
                proposal_locks::require_active_session()?;
                recovery = &ironwood::Recovery::Compact;
                attempt = 1;
                self.apart_since.set(None);
            }
            let updated = write_between_waits(async {
                match (pool, recovery) {
                    (Pool::Ironwood, ironwood::Recovery::Private(origin)) => self
                        .server
                        .update_private(db, origin, &RecoveryTransport::new())
                        .await
                        .map(Some),
                    (Pool::Ironwood, ironwood::Recovery::Compact) => {
                        self.server.update_compact(&self.network, db, pool).await
                    }
                    (_, ironwood::Recovery::Unavailable) => {
                        unreachable!("missing server handled before update")
                    }
                    _ => {
                        (self.server)
                            .update_compact_frozen(&self.network, db, pool, last_frozen_block)
                            .await
                    }
                }
            })
            .await;
            match updated {
                Ok(tree) => {
                    self.apart_since.set(None);
                    return tree.ok_or("The note tree is empty".into());
                }
                // The private server is also unavailable while it publishes a new block.
                Err(error)
                    if (matches!(error, TreeError::Behind) || ironwood::unavailable(&error))
                        && self.wait_for_block().await => {}
                Err(error)
                    if matches!(recovery, ironwood::Recovery::Private(_))
                        && ironwood::unavailable(&error)
                        && prompt.is_some() =>
                {
                    recovery = &ironwood::Recovery::Unavailable;
                }
                Err(TreeError::Wallet(_) | TreeError::Compact(_)) if attempt < TREE_ATTEMPTS => {
                    attempt += 1;
                    tokio::time::sleep(Duration::from_secs(1)).await;
                }
                Err(error) => return Err(format!("Update the note tree: {error}")),
            }
        }
    }
}

/// Holds the wallet write lock whenever `work` runs, but not while it waits for the server.
/// The library writes a tree in many small parts, and a sync that met one of them would fail
/// with a locked database. Before each run it lets a waiting writer go first, for at most
/// [`STEP_ASIDE_MAX`]. Runs on a thread that may block.
async fn write_between_waits<T>(work: impl Future<Output = T>) -> T {
    let mut work = pin!(work);
    poll_fn(|cx| {
        let stepped_aside = Instant::now();
        while writers_waiting() && stepped_aside.elapsed() < STEP_ASIDE_MAX {
            sleep(Duration::from_millis(2));
        }
        with_wallet_db_write_lock("key_switch.trees", || work.as_mut().poll(cx))
    })
    .await
}

/// Takes the reserved transaction `id` out of the proposal store, so that nothing makes it
/// twice. `None` if `id` is an ordinary proposal.
pub(in super::super) fn claim(id: u64, send_flow_id: &str) -> Result<Option<Transfer>, String> {
    proposal_locks::require_active_session()?;
    let mut store = PROPOSAL_STORE
        .lock()
        .map_err(|e| format!("Lock proposal store: {e}"))?;
    match store.transfers.get(&id) {
        Some(transfer) if transfer.send_flow_id != send_flow_id => Err("Send flow mismatch".into()),
        _ => Ok(store.transfers.remove(&id)),
    }
}

/// The payload that a Keystone answers to approve the reserved transaction `id`, or `None` if
/// `id` is an ordinary proposal. Building it takes a few seconds the first time.
pub(crate) async fn sign_request(
    db_path: &str,
    lightwalletd_url: &str,
    id: u64,
    send_flow_id: &str,
) -> Result<Option<Vec<u8>>, String> {
    let Some(transfer) = peek(id, send_flow_id)? else {
        return Ok(None);
    };
    if let Some(unsigned) = &transfer.unsigned {
        return unsigned.keystone_request().map(Some).map_err(message);
    }
    let What::Library(proposal) = &transfer.what else {
        return Err("A Keystone can't approve this yet".into());
    };
    let keys = keystone::viewing_keys(db_path, transfer.account)?
        .ok_or("The Keystone hasn't shared this account's new keys")?;
    let unsigned = transfer.build(db_path, lightwalletd_url, id, proposal, keys);
    let unsigned = unsigned.await?;
    let request = unsigned.keystone_request().map_err(message)?;
    let mut store = PROPOSAL_STORE
        .lock()
        .map_err(|e| format!("Lock proposal store: {e}"))?;
    let stored = store.transfers.get_mut(&id).ok_or("Proposal not found")?;
    stored.unsigned = Some(Arc::new(unsigned));
    Ok(Some(request))
}

/// Finishes the reserved transaction `id` with the Keystone's `reply` to [`sign_request`],
/// stores it, and sends it. `None` if `id` is an ordinary proposal.
pub(crate) async fn finish(
    db_path: &str,
    lightwalletd_url: &str,
    id: u64,
    send_flow_id: &str,
    reply: &[u8],
) -> Result<Option<ExecuteProposalResult>, WalletFailure> {
    let Some(mut transfer) = claim(id, send_flow_id)? else {
        return Ok(None);
    };
    let (unsigned, reply) = (transfer.unsigned.take(), reply.to_vec());
    let made = async {
        let unsigned = unsigned.and_then(Arc::into_inner);
        let unsigned = unsigned.ok_or("The Keystone wasn't asked yet")?;
        let approve = move |unsigned: &Unsigned<_>| unsigned.read_keystone_approval(&reply);
        transfer.make(db_path, id, unsigned, approve).await
    };
    let made = made.await;
    let sent = transfer.settle(db_path, lightwalletd_url, id, made).await;
    sent.map(Some)
}

/// A prompt lives only as long as the proposal and only on public networks.
pub(crate) fn set_recovery_prompt(
    id: u64,
    send_flow_id: &str,
    prompt: ironwood::Prompt,
) -> Result<(), String> {
    let mut store = PROPOSAL_STORE
        .lock()
        .map_err(|e| format!("Lock proposal store: {e}"))?;
    if let Some(transfer) = store.transfers.get_mut(&id) {
        if transfer.send_flow_id != send_flow_id {
            return Err("Send flow mismatch".into());
        }
        if transfer.spends_ironwood()
            && ironwood::recovery(transfer.network, None) == ironwood::Recovery::Unavailable
        {
            transfer.confirm_public = Some(prompt);
        }
    }
    Ok(())
}

/// The reserved transaction `id`, which stays in the proposal store. `None` if `id` is an
/// ordinary proposal.
fn peek(id: u64, send_flow_id: &str) -> Result<Option<Transfer>, String> {
    let store = PROPOSAL_STORE
        .lock()
        .map_err(|e| format!("Lock proposal store: {e}"))?;
    match store.transfers.get(&id) {
        Some(transfer) if transfer.send_flow_id != send_flow_id => Err("Send flow mismatch".into()),
        transfer => Ok(transfer.cloned()),
    }
}

impl Transfer {
    /// Makes the transaction with the seed of a software account, stores it, and sends it.
    pub(in super::super) async fn execute(
        self,
        db_path: &str,
        lightwalletd_url: &str,
        id: u64,
        load_seed: impl FnOnce(WalletNetwork, AccountUuid) -> Result<SecretVec<u8>, String>,
    ) -> Result<ExecuteProposalResult, WalletFailure> {
        let made = async {
            let seed = load_seed(self.network, self.account)?;
            let (keys, index) = spending_keys(db_path, self.network, self.account, &seed)?;
            match &self.what {
                What::Library(proposal) => {
                    let viewing = keys.viewing_keys().ok_or("The seed has no new keys")?;
                    let unsigned = self.build(db_path, lightwalletd_url, id, proposal, viewing);
                    let approve = move |unsigned: &Unsigned<_>| keys.approve(unsigned);
                    self.make(db_path, id, unsigned.await?, approve).await
                }
                What::Withdraw(withdrawal) => {
                    let to = quantum_safe_receiver(self.network, &seed, index, self.target_height)?;
                    (self.withdraw(db_path, lightwalletd_url, id, withdrawal, keys, to)).await
                }
                #[cfg(feature = "bonsai-regtest")]
                What::Shield(reviewed) => {
                    let keys = Keys {
                        network: self.network,
                        seed,
                        index,
                    };
                    (self.shield(db_path, lightwalletd_url, id, reviewed, keys)).await
                }
            }
        };
        let made = made.await;
        self.settle(db_path, lightwalletd_url, id, made).await
    }

    /// Whether it spends notes of the Ironwood pool, whose paths can come from a private server.
    fn spends_ironwood(&self) -> bool {
        let is_ironwood = |input: &OutputRef| input.pool() == PoolType::IRONWOOD;
        self.inputs().iter().any(is_ironwood)
    }

    /// Builds the transaction of `proposal` with the account's `keys`, up to its approval, and
    /// reserves its notes until it expires. It refers to the newest note trees that the server at
    /// `lightwalletd_url` and the wallet both have.
    async fn build(
        &self,
        db_path: &str,
        lightwalletd_url: &str,
        id: u64,
        proposal: &Proposal<AccountUuid>,
        keys: ViewingKeys,
    ) -> Result<Unsigned<AccountUuid>, String> {
        let network = self.network;
        let expiry = live_context(lightwalletd_url, network, self.target_height)
            .await?
            .expiry_height;
        with_wallet_db_write_lock("key_switch.keep_reserved", || {
            let mut db = open_wallet_db(db_path, network)?;
            self.keep_reserved(&mut db, db_path, id, expiry)
        })?;
        let channel = open_lwd_transport(lightwalletd_url)
            .await
            .map_err(|e| format!("Connect to the note tree server: {e}"))?;
        let (transfer, proposal) = (self.clone(), proposal.clone());
        let db_path = db_path.to_owned();
        let built = tokio::task::spawn_blocking(move || {
            let mut db = open_wallet_db(&db_path, network)?;
            let trees = Trees::new(network, channel);
            let ironwood = if transfer.spends_ironwood() {
                trees.with_paths(&mut db, transfer.confirm_public.as_ref())?
            } else {
                trees.newest(&mut db, Pool::Ironwood)?
            };
            let frozen = proposal.terms().released();
            let frozen = frozen.map(|(pool, _)| trees.newest(&mut db, pool));
            let frozen = frozen.transpose()?;
            once_scanned(|| {
                prepare(&db, &network, &keys, &proposal, &ironwood, frozen.as_ref())
                    .map_err(message)
            })
        });
        built
            .await
            .map_err(|e| format!("Build the transaction: {e}"))?
    }

    /// Proves the transaction that `approve` approves, and stores it. The proofs take a while,
    /// so they are made without the wallet write lock, on a thread that may block.
    async fn make(
        &self,
        db_path: &str,
        id: u64,
        unsigned: Unsigned<AccountUuid>,
        approve: impl FnOnce(&Unsigned<AccountUuid>) -> Result<Approval, Error> + Send + 'static,
    ) -> Result<TxId, String> {
        let (db_path, network) = (db_path.to_owned(), self.network);
        let flow = self.send_flow_id.clone();
        let made = tokio::task::spawn_blocking(move || {
            let approval = approve(&unsigned).map_err(message)?;
            let proven = unsigned.prove(&approval, vec![]).map_err(message)?;
            once_scanned(|| {
                with_wallet_db_write_lock("key_switch.store", || {
                    // Fails if the user cancelled.
                    stored_proposal_lock(id, &flow)?;
                    let mut db = open_wallet_db(&db_path, network)?;
                    proven.store(&mut db).map_err(message)
                })
            })
        });
        made.await.map_err(|e| format!("Make the proofs: {e}"))?
    }

    /// Sends the transaction that was `made` and stored, or frees its notes if it wasn't.
    async fn settle(
        &self,
        db_path: &str,
        lightwalletd_url: &str,
        id: u64,
        made: Result<TxId, String>,
    ) -> Result<ExecuteProposalResult, WalletFailure> {
        let settled = finish_stored_proposal(id, &self.send_flow_id, made.is_err());
        let txid = match (made, settled) {
            (Ok(txid), settled) => {
                if let Err(error) = settled {
                    log::warn!("key switch: stored, but its reservation is left over: {error}");
                }
                txid
            }
            (Err(error), Ok(())) => return Err(error.into()),
            (Err(error), Err(cleanup)) => {
                return Err(format!(
                    "{error}; additionally failed to release proposal inputs: {cleanup}"
                )
                .into())
            }
        };
        let txids = [txid];
        let sent =
            broadcast_created_transactions(db_path, lightwalletd_url, self.network, &txids, "send");
        Ok(sent.await.into_execute_result())
    }
}

/// The keys of a software account, from its wallet's `seed`, and its place in that wallet.
pub(super) fn spending_keys(
    db_path: &str,
    network: WalletNetwork,
    account: AccountUuid,
    seed: &SecretVec<u8>,
) -> Result<(SpendingKeys, zip32::AccountId), String> {
    let account = open_wallet_db_for_read(db_path, network)?
        .get_account(account)
        .map_err(|e| e.to_string())?
        .ok_or("Account not found")?;
    let derivation = account
        .source()
        .key_derivation()
        .ok_or("No key derivation")?;
    let index = derivation.account_index();
    let keys = SpendingKeys::from_seed(&network, seed.expose_secret(), index)
        .ok_or("The seed has no spending keys")?;
    let viewing = keys.viewing_keys().ok_or("The seed has no new keys")?;
    if account.ufvk().and_then(|ufvk| ufvk.orchard()) != Some(viewing.legacy_viewing_key()) {
        return Err("The seed does not belong to this account".into());
    }
    Ok((keys, index))
}

/// The account's fixed Quantum-Safe receiver, the one that Receive shows. Discovery of the
/// account's Quantum-Safe funds always covers it.
fn quantum_safe_receiver(
    network: WalletNetwork,
    seed: &SecretVec<u8>,
    account: zip32::AccountId,
    target: BlockHeight,
) -> Result<PqTransparentReceiver, String> {
    let mut signer = SeedPqSigner::new(seed, &network, target).map_err(|e| e.to_string())?;
    let first = PqKeyIndex::ZERO..PqKeyIndex::new(1).ok_or("Bad key index")?;
    let policy = PqKeyPolicy::first_slice();
    export_pq_receivers(&mut signer, &network, account, policy, first, target)
        .map_err(|e| format!("Derive the Quantum-Safe address: {e}"))?
        .first()
        .map(|exported| exported.receiver)
        .ok_or("The seed has no Quantum-Safe address".into())
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::wallet::db::with_wallet_db_write_lock_until;

    #[tokio::test(start_paused = true)]
    async fn a_new_block_has_the_whole_catch_up_time_once() {
        let server = tonic::transport::Endpoint::from_static("http://127.0.0.1:1").connect_lazy();
        let trees = Trees::new(WalletNetwork::Regtest, server);
        let start = tokio::time::Instant::now();
        while trees.wait_for_block().await {}
        assert_eq!(start.elapsed(), CATCH_UP_WAIT);
        // A caller that starts the whole transaction again doesn't get the time again.
        assert!(!trees.wait_for_block().await);
    }

    #[tokio::test]
    async fn a_tree_update_holds_the_write_lock_except_while_it_waits() {
        let (reply, answer) = tokio::sync::oneshot::channel();
        write_between_waits(async {
            let soon = Instant::now() + Duration::from_millis(20);
            let other = std::thread::spawn(move || {
                let locked = with_wallet_db_write_lock_until("test", soon, || ()).is_err();
                // Only answers once it has the lock.
                std::thread::spawn(|| with_wallet_db_write_lock("test", || reply.send(())));
                locked
            });
            assert!(other.join().unwrap());
            answer.await.unwrap();
        })
        .await;
    }
}
