//! One reserved key switch, from its notes to a stored transaction.

use std::{
    cell::Cell,
    future::{poll_fn, Future},
    pin::pin,
    thread::sleep,
    time::{Duration, Instant},
};

use secrecy::{ExposeSecret, SecretVec};
use tokio::runtime::Handle;
use tonic::transport::Channel;
use zakura_pir_client::recovery_witness::{
    ztreamer::{Error as TreeError, RootTrust, Ztreamer},
    TreeState,
};
use zcash_client_backend::{
    data_api::{Account as _, OutputLockStore, WalletRead},
    pq_shielded::{draft, Draft, Error, Proposal, Proven, SpendingKeys, ViewingKeys},
    recovery::zakura_recovery_tree::Pool,
    wallet::{LockOwner, OutputRef},
};
use zcash_client_sqlite::{error::SqliteClientError, AccountUuid};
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
use super::{message, MUST_SYNC};
use crate::wallet::{
    db::{with_wallet_db_write_lock, writers_waiting},
    failure::WalletFailure,
    network::WalletNetwork,
    sync_engine::open_lwd_transport,
};

/// How often work on a note tree runs when a new block or another writer gets in its way.
/// A server that is behind the wallet, or ahead of it, has [`CATCH_UP_WAIT`] instead.
const TREE_ATTEMPTS: u32 = 5;

/// The longest that a tree update waits for other writers before one of its own writes.
const STEP_ASIDE_MAX: Duration = Duration::from_millis(250);

/// A transaction whose notes are reserved.
#[derive(Clone)]
pub(in super::super) struct Transfer {
    pub(super) account: AccountUuid,
    pub(super) network: WalletNetwork,
    pub(super) send_flow_id: String,
    pub(super) target_height: BlockHeight,
    /// The key switch, as the user reviewed it.
    proposal: Proposal<AccountUuid>,
}

impl Transfer {
    /// A transaction for a block at `target_height`.
    pub(super) fn new(
        account: AccountUuid,
        network: WalletNetwork,
        send_flow_id: &str,
        target_height: BlockHeight,
        proposal: Proposal<AccountUuid>,
    ) -> Self {
        Self {
            account,
            network,
            send_flow_id: send_flow_id.to_owned(),
            target_height,
            proposal,
        }
    }

    fn inputs(&self) -> Vec<OutputRef> {
        let notes = self.proposal.terms().inputs().iter().map(|(note, _)| {
            let pool = PoolType::Shielded(note.protocol());
            OutputRef::new(*note.txid(), pool, note.output_index().into())
        });
        notes.collect()
    }

    /// Reserves its notes and stores it for [`Self::execute`]. The caller holds the wallet write
    /// lock.
    pub(super) fn reserve(mut self, db: &mut WalletDatabase, db_path: &str) -> Result<u64, String> {
        ensure_send_outside_upgrade_edge(&self.network, self.target_height)?;
        let expiry = send_proposal_lock_expiry(&self.network, self.target_height);
        let (inputs, flow) = (self.inputs(), &self.send_flow_id);
        let (id, owner) = reserve_proposal_inputs(db, db_path, self.network, inputs, expiry, flow)?;
        self.proposal = self.proposal.locked_by(owner);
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

/// The rehashed note trees, whose roots NU9 proofs refer to, as the server has them.
pub(super) struct Trees<'a> {
    network: WalletNetwork,
    server: Ztreamer<'a>,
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
            server: Ztreamer::new(channel, name, RootTrust::TrustedEndpoint),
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

    /// The newest anchor of `pool`'s tree, once the wallet's part of it is up to date. The
    /// Sapling and Orchard trees stopped growing at NU9. The library takes an Ironwood anchor
    /// only from the last update, even for a transaction that spends no Ironwood notes. Runs on a
    /// thread that may block.
    pub(super) fn newest(&self, db: &mut WalletDatabase, pool: Pool) -> Result<TreeState, String> {
        Handle::current().block_on(self.update(db, pool))
    }

    /// Updates the wallet's part of `pool`'s tree. Other writers can go first while this
    /// downloads. Each write checks what it extends, so an update that met a new block or
    /// another writer can start again.
    async fn update(&self, db: &mut WalletDatabase, pool: Pool) -> Result<TreeState, String> {
        let last_frozen_block = self
            .network
            .activation_height(NetworkUpgrade::Nu9)
            .map(|height| u32::from(height) - 1)
            .ok_or("The network has no NU9")?;
        let mut attempt = 1;
        loop {
            let updated = write_between_waits(async {
                match pool {
                    Pool::Ironwood => self.server.update_compact(&self.network, db, pool).await,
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
                Err(TreeError::Behind) if self.wait_for_block().await => {}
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
            let keys = spending_keys(db_path, self.network, self.account, &seed)?;
            let viewing = keys.viewing_keys().ok_or("The seed has no new keys")?;
            let draft = self.draft(db_path, lightwalletd_url, id, viewing.clone());
            let draft = draft.await?;
            // The proofs take a while.
            let made = tokio::task::spawn_blocking(move || {
                let unsigned = draft.build(&viewing).map_err(message)?;
                let approval = keys.approve(&unsigned).map_err(message)?;
                // The library also takes the scripts of coins, of which these spend none.
                unsigned.prove(&approval, vec![]).map_err(message)
            });
            let made = made.await.map_err(|e| format!("Make the proofs: {e}"))??;
            self.store(db_path, id, made).await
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

    /// Drafts the transaction, up to its approval by the account with these `keys`, and reserves
    /// its inputs until it expires. It refers to the newest note trees that the server at
    /// `lightwalletd_url` and the wallet both have, the Ironwood tree and maybe one of a frozen
    /// pool.
    async fn draft(
        &self,
        db_path: &str,
        lightwalletd_url: &str,
        id: u64,
        keys: ViewingKeys,
    ) -> Result<Draft<AccountUuid>, String> {
        let network = self.network;
        let channel = self
            .reserve_and_connect(db_path, lightwalletd_url, id)
            .await?;
        let transfer = self.clone();
        let db_path = db_path.to_owned();
        let drafted = tokio::task::spawn_blocking(move || {
            let mut db = open_wallet_db(&db_path, network)?;
            let trees = Trees::new(network, channel);
            let ironwood = trees.newest(&mut db, Pool::Ironwood)?;
            let proposal = &transfer.proposal;
            let frozen = proposal.terms().released();
            let frozen = frozen.map(|(pool, _)| trees.newest(&mut db, pool));
            let frozen = frozen.transpose()?;
            let keys = Some(&keys);
            once_scanned(|| {
                draft(&db, &network, keys, proposal, &ironwood, frozen.as_ref()).map_err(message)
            })
        });
        drafted
            .await
            .map_err(|e| format!("Build the transaction: {e}"))?
    }

    /// Stores a complete transaction.
    async fn store(
        &self,
        db_path: &str,
        id: u64,
        made: Proven<AccountUuid>,
    ) -> Result<TxId, String> {
        let (transfer, db_path) = (self.clone(), db_path.to_owned());
        let stored = tokio::task::spawn_blocking(move || {
            once_scanned(|| {
                with_wallet_db_write_lock("key_switch.store", || {
                    // Fails if the user cancelled.
                    stored_proposal_lock(id, &transfer.send_flow_id)?;
                    transfer.store_now(&db_path, &made)
                })
            })
        });
        stored
            .await
            .map_err(|e| format!("Store the transaction: {e}"))?
    }

    /// Stores what was `made`. The caller holds the wallet write lock.
    fn store_now(&self, db_path: &str, made: &Proven<AccountUuid>) -> Result<TxId, String> {
        let mut db = open_wallet_db(db_path, self.network)?;
        let stored = db.transactionally(|db| made.store(db).map_err(Unstored));
        stored.map_err(|Unstored(error)| message(error))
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

/// Why [`Transfer::store`] rolled back.
struct Unstored(Error<SqliteClientError>);

impl From<rusqlite::Error> for Unstored {
    fn from(error: rusqlite::Error) -> Self {
        Self(Error::Wallet(error.into()))
    }
}

/// The keys of a software account, from its wallet's `seed`.
pub(super) fn spending_keys(
    db_path: &str,
    network: WalletNetwork,
    account: AccountUuid,
    seed: &SecretVec<u8>,
) -> Result<SpendingKeys, String> {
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
    Ok(keys)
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
