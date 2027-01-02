//! One reserved key switch or payment, from its notes to a stored transaction.

use std::{
    cell::Cell,
    convert::Infallible,
    future::{poll_fn, Future},
    pin::pin,
    sync::Arc,
    thread::sleep,
    time::{Duration, Instant},
};

use secrecy::{ExposeSecret, SecretVec};
use tokio::runtime::Handle;
use tonic::transport::Channel;
use transparent::address::{Script, TransparentAddress};
use zakura_pir_client::recovery_witness::{
    ztreamer::{compact_preparation, Error as TreeError, Preparation, RootTrust, Ztreamer},
    TreeState,
};
use zakura_pq_keys::{PqKeyIndex, PqKeyPolicy, SeedPqSigner};
use zcash_client_backend::{
    data_api::{Account as _, OutputLockStore, WalletRead},
    pq_shielded::{
        draft, hybrid_ironwood, sign_coins, Approval, Draft, Error, IronwoodPayment, OldPool,
        Proposal, Proven, Request, SaplingWithdrawal, SpendingKeys, Unsigned, ViewingKeys,
    },
    pq_transparent::{export_pq_receivers, PqTransparentReceiver},
    recovery::{zakura_recovery_tree::Pool, RecoveryTreeRead},
    wallet::{LockOwner, OutputRef},
};
use zcash_client_sqlite::{error::SqliteClientError, AccountUuid};
use zcash_keys::keys::UnifiedSpendingKey;
use zcash_primitives::transaction::v7::ironwood_joinsplit::Effects;
#[cfg(feature = "bonsai-hardware")]
use zcash_primitives::transaction::v7::PqSighashVariant;
use zcash_protocol::{
    consensus::{BlockHeight, NetworkUpgrade, Parameters},
    PoolType, TxId,
};

#[cfg(feature = "bonsai-hardware")]
use super::super::bonsai::keystone::SigningTime;
use super::super::{
    finish_stored_proposal,
    hardware_authority::CATCH_UP_WAIT,
    open_wallet_db, open_wallet_db_for_read,
    pool_migration::PoolCrossing,
    proposal_locks, reserve_proposal_inputs,
    send::{
        broadcast_created_transactions, ensure_send_outside_upgrade_edge, live_context,
        send_proposal_lock_expiry, ExecuteProposalResult,
    },
    stored_proposal_lock, WalletDatabase, PROPOSAL_STORE,
};
use super::{ironwood, keystone, message, MUST_SYNC};
use crate::wallet::{
    db::{
        open_existing_wallet_db_with_timeout, open_wallet_db_readonly_with_timeout,
        with_wallet_db_write_lock, writers_waiting, READ_DB_BUSY_TIMEOUT, WALLET_DB_BUSY_TIMEOUT,
    },
    failure::{FailureCode, WalletFailure},
    network::WalletNetwork,
    pir_config::selected_server_base,
    sync_engine::{discovery, enhancement::RecoveryTransport, gift_card_claim, open_lwd_transport},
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
    pub(super) what: What,
    /// Who gets the Quantum-Safe coins that it spends, and how much. Activity shows that.
    pub(super) withdraws: Option<(String, u64)>,
    /// How far a Keystone's approval is. `None` until [`sign_request`].
    pub(super) device: Option<Device>,
    pub(super) confirm_public: Option<ironwood::Prompt>,
    /// Whether the wallet is a Gift Card's, which skips blocks.
    pub(super) is_card: bool,
}

/// A transaction that a Keystone approves. Its scans and proofs take minutes, so nothing but the
/// user drops one that can still be finished.
#[derive(Clone)]
pub(super) enum Device {
    /// Waits for a reply that approves it.
    Asked(Arc<Draft<AccountUuid>>),
    Approved(Arc<Approved>),
    /// Waits for the wallet to scan the newest block.
    Proven(Arc<Made>),
}

/// A transaction with everything that its account signs, the scripts of its coins included.
pub(super) type Approved = (Unsigned<AccountUuid>, Approval, Vec<Script>);

/// A complete transaction that the wallet has yet to store.
pub(super) struct Made {
    transaction: Proven<AccountUuid>,
    /// The account's new keys, if they came from its Keystone.
    shared: Option<ViewingKeys>,
}

/// What a [`Transfer`] does, as the user reviewed it.
#[derive(Clone)]
pub(super) enum What {
    /// A key switch, a payment from the new keys, or a move of coins to a shielded address.
    Library(Proposal<AccountUuid>),
    /// A withdrawal from Sapling.
    Withdraw(SaplingWithdrawal<AccountUuid>),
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
            withdraws: None,
            device: None,
            confirm_public: None,
            is_card: false,
        }
    }

    fn inputs(&self) -> Vec<OutputRef> {
        let (notes, coins) = match &self.what {
            What::Library(proposal) => (proposal.terms().inputs(), proposal.terms().coins()),
            What::Withdraw(withdrawal) => (withdrawal.inputs(), None),
        };
        let notes = notes.iter().map(|(note, _)| {
            let pool = PoolType::Shielded(note.protocol());
            OutputRef::new(*note.txid(), pool, note.output_index().into())
        });
        // Quantum-Safe coins have no locks.
        let coins = coins.map(|coins| coins.transparent().inputs());
        let coins = coins.into_iter().flatten().map(|coin| {
            let pool = PoolType::Transparent;
            OutputRef::new(*coin.prevout_txid(), pool, *coin.prevout_index())
        });
        notes.chain(coins).collect()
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
    let (pool, prepared) = match super::old_pool(crossing) {
        Some(OldPool::Orchard) => (Pool::Orchard, &PREPARED_ORCHARD),
        // The spend itself gets the paths of Ironwood notes.
        Some(OldPool::Ironwood) => return Ok(()),
        None => match PoolCrossing::from_stored(crossing)? {
            PoolCrossing::OrchardToIronwood => (Pool::Orchard, &PREPARED_ORCHARD),
            PoolCrossing::SaplingToIronwood => (Pool::Sapling, &PREPARED_SAPLING),
        },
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
    recovery: ironwood::Recovery,
    server: Ztreamer<'a>,
    /// Since when the server and the wallet don't have the same newest block.
    apart_since: Cell<Option<tokio::time::Instant>>,
    /// The path of a Gift Card's wallet, and the server to scan the newest blocks from. No sync
    /// does that for it.
    card: Option<(String, Channel)>,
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
            recovery: ironwood::recovery(network, selected_server_base()),
            server: Ztreamer::new(channel, name, RootTrust::TrustedEndpoint),
            apart_since: Cell::new(None),
            card: None,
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

    /// The newest anchor of `pool`'s tree, once the wallet's part of it is up to date. The
    /// Sapling and Orchard trees stopped growing at NU9. The library takes an Ironwood anchor
    /// only from the last update, even for a transaction that spends no Ironwood notes. `prompt`
    /// asks before a public download of the Ironwood tree. Runs on a thread that may block.
    pub(super) fn newest(
        &self,
        db: &mut WalletDatabase,
        pool: Pool,
        prompt: Option<&ironwood::Prompt>,
    ) -> Result<TreeState, String> {
        Handle::current().block_on(self.update(db, pool, prompt))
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
            if let Some((path, server)) = &self.card {
                let scan = gift_card_claim::scan_to_tip(db, path, self.network, server);
                write_between_waits(scan).await?;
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
    if let Some(Device::Asked(draft)) = &transfer.device {
        return draft.keystone_request().map(Some).map_err(message);
    }
    let What::Library(proposal) = &transfer.what else {
        return Err("A Keystone can't approve this yet".into());
    };
    let keys = keystone::viewing_keys(db_path, transfer.network, transfer.account)?;
    let draft = transfer.draft(db_path, lightwalletd_url, id, proposal, keys);
    let draft = draft.await?;
    let request = draft.keystone_request().map_err(message)?;
    keep(id, Device::Asked(Arc::new(draft)))?;
    Ok(Some(request))
}

/// Whether the reserved transaction `id` is a key switch, which a Keystone needs minutes for.
pub(crate) fn switches_keys(id: u64, send_flow_id: &str) -> Result<bool, String> {
    Ok(peek(id, send_flow_id)?.is_some_and(|transfer| {
        matches!(&transfer.what, What::Library(proposal)
            if !matches!(proposal.terms().request(), Request::IronwoodPayment(_)))
    }))
}

/// How long a Keystone takes to sign for the coins of the reserved transaction `id`, or `None` if
/// it spends none.
#[cfg(feature = "bonsai-hardware")]
pub(crate) fn coins_signing_time(
    id: u64,
    send_flow_id: &str,
) -> Result<Option<SigningTime>, String> {
    let transfer = peek(id, send_flow_id)?;
    let Some(What::Library(proposal)) = transfer.map(|transfer| transfer.what) else {
        return Ok(None);
    };
    let Some(coins) = proposal.terms().coins() else {
        return Ok(None);
    };
    let legacy = coins.transparent().inputs().len();
    let quantum_safe = coins.pq_transparent();
    let inputs = quantum_safe.inputs();
    let shared = matches!(quantum_safe.sighash_variant(), Ok(PqSighashVariant::Shared));
    let signatures = if shared { 1 } else { inputs.len() };
    let script = inputs.first().map_or(0, |input| {
        let parameters = input.coin().parameters();
        parameters.public_key_bytes() + parameters.signature_bytes()
    });
    let count = legacy + inputs.len();
    let reply = 107 * legacy + script * signatures;
    Ok((count > 0).then(|| SigningTime::new(count, signatures, reply)))
}

/// What the reserved payment `id` moves to the account's new keys, or `None` if it doesn't
/// switch them.
pub(crate) fn moved_by_payment(id: u64, send_flow_id: &str) -> Result<Option<u64>, String> {
    Ok(
        peek(id, send_flow_id)?.and_then(|transfer| match &transfer.what {
            What::Library(proposal) => proposal.terms().key_switch_change(),
            _ => None,
        }),
    )
}

/// Takes the Keystone's `reply` to [`sign_request`] for [`finish`], or returns false if `id` is an
/// ordinary proposal. A reply that doesn't approve the reserved transaction `id` changes nothing,
/// so the user can scan again.
pub(crate) fn read_reply(id: u64, send_flow_id: &str, reply: &[u8]) -> Result<bool, String> {
    let Some(transfer) = peek(id, send_flow_id)? else {
        return Ok(false);
    };
    match transfer.device {
        None => return Err("The Keystone wasn't asked yet".into()),
        Some(Device::Asked(draft)) => {
            let approved = draft.read_keystone_approval(reply).map_err(message)?;
            keep(id, Device::Approved(Arc::new(approved)))?;
        }
        Some(Device::Approved(_) | Device::Proven(_)) => {}
    }
    Ok(true)
}

/// Finishes the reserved transaction `id` with the Keystone's `reply` to [`sign_request`],
/// stores it, and sends it. `None` if `id` is an ordinary proposal.
///
/// If the wallet can't store it yet, the transaction waits for another call with the same reply,
/// which the code [`FailureCode::RetryAfterRecovery`] says.
pub(crate) async fn finish(
    db_path: &str,
    lightwalletd_url: &str,
    id: u64,
    send_flow_id: &str,
    reply: &[u8],
) -> Result<Option<ExecuteProposalResult>, WalletFailure> {
    if !read_reply(id, send_flow_id, reply)? {
        return Ok(None);
    }
    let mut transfer = claim(id, send_flow_id)?.ok_or("Proposal not found")?;
    let made = match transfer.device.take() {
        Some(Device::Proven(made)) => Ok(made),
        Some(Device::Approved(approved)) => match Arc::into_inner(approved) {
            Some(approved) => prove(true, move || Ok(approved)).await,
            None => Err("The transaction is already being made".into()),
        },
        _ => Err("The Keystone hasn't approved this".into()),
    };
    let stored = match made {
        Ok(made) => match transfer.store(db_path, id, made.clone()).await {
            Err(error) if error == MUST_SYNC => {
                put_back(id, transfer, Device::Proven(made))?;
                return Err(WalletFailure::coded(FailureCode::RetryAfterRecovery, error));
            }
            stored => stored,
        },
        Err(error) => Err(error),
    };
    let sent = transfer.settle(db_path, lightwalletd_url, id, stored).await;
    sent.map(Some)
}

/// Remembers how far the Keystone's approval of the reserved transaction `id` is.
fn keep(id: u64, device: Device) -> Result<(), String> {
    let mut store = PROPOSAL_STORE
        .lock()
        .map_err(|e| format!("Lock proposal store: {e}"))?;
    let transfer = store.transfers.get_mut(&id).ok_or("Proposal not found")?;
    transfer.device = Some(device);
    Ok(())
}

/// Returns a transaction that [`claim`] took out, unless the user has cancelled it meanwhile.
fn put_back(id: u64, transfer: Transfer, device: Device) -> Result<(), String> {
    let device = Some(device);
    let mut store = PROPOSAL_STORE
        .lock()
        .map_err(|e| format!("Lock proposal store: {e}"))?;
    if !store.locks.contains_key(&id) {
        return Err("Proposal not found".into());
    }
    store.transfers.insert(id, Transfer { device, ..transfer });
    Ok(())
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
        if !matches!(transfer.what, What::Withdraw(_))
            && ironwood::recovery(transfer.network, None) == ironwood::Recovery::Unavailable
        {
            transfer.confirm_public = Some(prompt);
        }
    }
    Ok(())
}

/// The reserved transaction `id`, which stays in the proposal store. `None` if `id` is an
/// ordinary proposal.
pub(super) fn peek(id: u64, send_flow_id: &str) -> Result<Option<Transfer>, String> {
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
                    let shared = Some(viewing.clone());
                    let draft = self.draft(db_path, lightwalletd_url, id, proposal, shared);
                    let draft = draft.await?;
                    let (transfer, proposal) = (self.clone(), proposal.clone());
                    let db_path_now = db_path.to_owned();
                    let made = prove(false, move || {
                        let unsigned = draft.build(&viewing).map_err(message)?;
                        let approval = keys.approve(&unsigned).map_err(message)?;
                        let sign = |coins| {
                            let effects = unsigned.effects();
                            transfer.coin_scripts(&db_path_now, coins, effects, &seed, index)
                        };
                        let scripts = proposal.terms().coins().map(sign).transpose()?;
                        Ok((unsigned, approval, scripts.unwrap_or_default()))
                    });
                    self.store(db_path, id, made.await?).await
                }
                What::Withdraw(withdrawal) => {
                    let to = quantum_safe_receiver(self.network, &seed, index, self.target_height)?;
                    let proposal = withdrawal.clone().to(to).map_err(message)?;
                    (self.withdraw(db_path, lightwalletd_url, id, proposal, keys)).await
                }
            }
        };
        let made = made.await;
        self.settle(db_path, lightwalletd_url, id, made).await
    }

    async fn reserve_and_connect(
        &self,
        db_path: &str,
        lightwalletd_url: &str,
        id: u64,
    ) -> Result<Channel, String> {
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
        Ok(channel)
    }

    /// Drafts the transaction of `proposal`, up to its approval by the account with these `keys`,
    /// and reserves its inputs until it expires. It refers to the newest note trees that the
    /// server at `lightwalletd_url` and the wallet both have, the Ironwood tree and maybe one of a
    /// frozen pool.
    pub(super) async fn draft(
        &self,
        db_path: &str,
        lightwalletd_url: &str,
        id: u64,
        proposal: &Proposal<AccountUuid>,
        keys: Option<ViewingKeys>,
    ) -> Result<Draft<AccountUuid>, String> {
        let network = self.network;
        let hybrid = self.hybrid_network(proposal)?;
        let channel = self
            .reserve_and_connect(db_path, lightwalletd_url, id)
            .await?;
        let (transfer, proposal) = (self.clone(), proposal.clone());
        let db_path = db_path.to_owned();
        let drafted = tokio::task::spawn_blocking(move || {
            let mut db = open_wallet_db(&db_path, network)?;
            let trees = Trees {
                card: transfer.is_card.then(|| (db_path, channel.clone())),
                ..Trees::new(network, channel)
            };
            let prompt = transfer.confirm_public.as_ref();
            let ironwood = trees.newest(&mut db, Pool::Ironwood, prompt)?;
            let frozen = proposal.terms().released();
            let frozen = frozen.map(|(pool, _)| trees.newest(&mut db, pool, None));
            let frozen = frozen.transpose()?;
            let keys = keys.as_ref();
            once_scanned(|| match hybrid {
                None => draft(&db, &network, keys, &proposal, &ironwood, frozen.as_ref())
                    .map_err(message),
                Some(domain) => {
                    let keys = keys.ok_or("Scan the new keys of this account first")?;
                    let history = transfer.history(&db, domain)?;
                    hybrid_ironwood::draft(&db, &network, keys, &proposal, &ironwood, &history)
                        .map_err(message)
                }
            })
        });
        drafted
            .await
            .map_err(|e| format!("Build the transaction: {e}"))?
    }

    /// The network of the hybrid address that `proposal` pays, or `None` if it pays none.
    fn hybrid_network(
        &self,
        proposal: &Proposal<AccountUuid>,
    ) -> Result<Option<hybrid_ironwood::Network>, String> {
        let Request::IronwoodPayment(payments) = proposal.terms().request() else {
            return Ok(None);
        };
        // The library pays a hybrid address alone.
        let Some(payment) = payments.first() else {
            return Ok(None);
        };
        super::check_recipient(
            self.network,
            &payment.recipient_address().to_string(),
            false,
        )
        .map_err(|e| e.message)
    }

    /// What the wallet knows of the account's hybrid payments, once that is complete.
    fn history(
        &self,
        db: &WalletDatabase,
        network: hybrid_ironwood::Network,
    ) -> Result<hybrid_ironwood::WalletHistory<AccountUuid>, String> {
        let birthday = db.get_wallet_birthday().map_err(|e| e.to_string())?;
        let birthday = birthday.ok_or(MUST_SYNC)?;
        // The change of a wallet that finds its payments by tag needs a tag too.
        let history = if discovery::Mode::current(self.network).scans() {
            hybrid_ironwood::WalletHistory::restore(db, network, birthday)
        } else {
            hybrid_ironwood::WalletHistory::restore_for_discovery(db, network, birthday)
        };
        let history = history.map_err(message)?;
        if !history.sender_ready(self.account) {
            return Err(MUST_SYNC.into());
        }
        Ok(history)
    }

    /// Signs for the `coins` that the transaction with these `effects` spends, with the wallet's
    /// `seed`.
    pub(super) fn coin_scripts(
        &self,
        db_path: &str,
        coins: &IronwoodPayment,
        effects: &Effects,
        seed: &SecretVec<u8>,
        index: zip32::AccountId,
    ) -> Result<Vec<Script>, String> {
        let network = self.network;
        let db = open_wallet_db_for_read(db_path, network)?;
        let keys = UnifiedSpendingKey::from_seed(&network, seed.expose_secret(), index)
            .map_err(|e| format!("Derive the transparent keys: {e:?}"))?;
        let key = |address: &TransparentAddress| {
            let known = db.get_transparent_address_metadata(self.account, address);
            let known = known.ok()??;
            let (scope, index) = (known.scope()?, known.address_index()?);
            keys.transparent().derive_secret_key(scope, index).ok()
        };
        let mut signer = SeedPqSigner::new(seed, &network, self.target_height)
            .map_err(|e| format!("Open the Quantum-Safe signer: {e}"))?;
        sign_coins(coins, effects, key, &mut signer).map_err(message::<Infallible>)
    }

    /// Stores a complete transaction, with the account's new keys if its Keystone shared them.
    pub(super) async fn store(
        &self,
        db_path: &str,
        id: u64,
        made: Arc<Made>,
    ) -> Result<TxId, String> {
        let (transfer, db_path) = (self.clone(), db_path.to_owned());
        let stored = tokio::task::spawn_blocking(move || {
            let What::Library(proposal) = &transfer.what else {
                return Err("A withdrawal from Sapling is stored when it is made".into());
            };
            let hybrid = transfer.hybrid_network(proposal)?;
            let txid = once_scanned(|| {
                with_wallet_db_write_lock("key_switch.store", || {
                    // Fails if the user cancelled.
                    stored_proposal_lock(id, &transfer.send_flow_id)?;
                    transfer.store_now(&db_path, proposal, hybrid, &made)
                })
            })?;
            #[cfg(feature = "bonsai-regtest")]
            if let Some((to, amount)) = &transfer.withdraws {
                let account = transfer.account;
                let shown = super::shield::record_withdrawal(
                    &db_path, account, proposal, to, *amount, &txid,
                );
                if let Err(e) = shown {
                    log::warn!("key switch: Activity shows the withdrawal once it is mined: {e}");
                }
            }
            Ok(txid)
        });
        stored
            .await
            .map_err(|e| format!("Store the transaction: {e}"))?
    }

    /// Stores what was `made` of `proposal`. The caller holds the wallet write lock.
    fn store_now(
        &self,
        db_path: &str,
        proposal: &Proposal<AccountUuid>,
        hybrid: Option<hybrid_ironwood::Network>,
        made: &Made,
    ) -> Result<TxId, String> {
        let network = self.network;
        let mut db = open_wallet_db(db_path, network)?;
        if let Some(domain) = hybrid {
            // Only an account whose new keys the wallet has can pay such an address.
            let history = self.history(&db, domain)?;
            return hybrid_ironwood::store(&mut db, &made.transaction, &history).map_err(message);
        }
        #[cfg(feature = "bonsai-regtest")]
        super::shield::check_coins(
            &db,
            db_path,
            network,
            self.account,
            proposal,
            made.transaction.transaction(),
        )?;
        let stored = db.transactionally(|db| {
            let txid = made.transaction.store(db).map_err(Unstored)?;
            if let Some(keys) = &made.shared {
                db.set_switched_viewing_keys(self.account, keys)
                    .map_err(|e| Unstored(Error::Wallet(e)))?;
            }
            Ok(txid)
        });
        stored.map_err(|Unstored(error)| message(error))
    }

    /// Sends the transaction that was `made` and stored, or frees its notes if it wasn't.
    pub(super) async fn settle(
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

/// Why [`Transfer::store`] rolled back.
struct Unstored(Error<SqliteClientError>);

impl From<rusqlite::Error> for Unstored {
    fn from(error: rusqlite::Error) -> Self {
        Self(Error::Wallet(error.into()))
    }
}

/// Makes the proofs of what `approve` returns, which takes a while, so it runs on a thread that
/// may block. The account's new keys are `shared` if they came from its Keystone.
pub(super) async fn prove(
    shared: bool,
    approve: impl FnOnce() -> Result<Approved, String> + Send + 'static,
) -> Result<Arc<Made>, String> {
    let made = tokio::task::spawn_blocking(move || {
        let (unsigned, approval, scripts) = approve()?;
        let shared = shared.then(|| unsigned.viewing_keys().clone());
        let transaction = unsigned.prove(&approval, scripts).map_err(message)?;
        Ok(Arc::new(Made {
            transaction,
            shared,
        }))
    });
    made.await.map_err(|e| format!("Make the proofs: {e}"))?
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
