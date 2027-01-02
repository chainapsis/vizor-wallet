//! Finds post-quantum payments by their tags on a private lookup server.
//!
//! The user picks how the wallet finds these payments ([`Mode`]):
//!
//! - Scanning downloads everyone's payloads and tries each. This module does nothing then.
//! - PIR asks the server for the wallet's own tags, privately, and scans ordinary blocks with the
//!   payloads that it returned. Only required restore history gets full payloads. A server
//!   failure leaves ordinary blocks unsearched until a later sync.
//! - Both scans in full, and only compares that with what the server knows.
//!
//! What the server returns is untrusted. The scan checks it against the blocks.

use std::{
    collections::BTreeSet,
    future::Future,
    ops::{Range, RangeInclusive},
    sync::{
        atomic::{AtomicBool, AtomicU8, Ordering},
        Mutex as SyncMutex, PoisonError,
    },
    time::{Duration, Instant},
};

use http::Method;
use tokio::sync::Mutex;
use zakura_pir_client::discovery::{Client, Error, Transport};
use zcash_client_backend::{
    data_api::{
        chain::{self, error::Error as ChainError, scan_cached_blocks},
        enhance_pir::EnhancementContext,
        DiscoveryStore, WalletRead, RESTORE_SCAN_MARGIN,
    },
    pq_shielded::hybrid_ironwood::{
        self, DiscoveryAnswer, DiscoverySession, Lookup, SupplementalPayloadError, TaggedOutput,
    },
};
use zcash_client_sqlite::{error::SqliteClientError, AccountUuid};
use zcash_keys::hybrid::delivery::tags;
use zcash_protocol::{
    consensus::{BlockHeight, NetworkUpgrade, Parameters},
    TxId,
};

use super::{
    block_source::{MemoryBlockSource, MemoryBlockSourceError},
    enhancement::transport::{RoutedHttpError, RoutedTransport},
    unless_exiting, SyncError, WalletDatabase,
};
use crate::wallet::{
    db::{
        open_existing_wallet_raw_conn_with_timeout, with_wallet_db_write_lock,
        WALLET_DB_BUSY_TIMEOUT,
    },
    network::WalletNetwork,
    pir_config::{client_origin, PirProduct},
};

/// How the wallet finds the post-quantum payments that it receives.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
#[repr(u8)]
pub(crate) enum Mode {
    #[default]
    Scanning,
    Pir,
    Both,
}

static MODE: AtomicU8 = AtomicU8::new(Mode::Scanning as u8);

impl Mode {
    /// The user's choice. Only devnet has these payments, so others always scan.
    pub(crate) fn current(network: WalletNetwork) -> Self {
        if network != WalletNetwork::Test {
            return Self::Scanning;
        }
        match MODE.load(Ordering::SeqCst) {
            mode if mode == Self::Pir as u8 => Self::Pir,
            mode if mode == Self::Both as u8 => Self::Both,
            _ => Self::Scanning,
        }
    }

    /// Whether to download everyone's payloads.
    pub(crate) fn scans(self) -> bool {
        self != Self::Pir
    }
}

/// Changes how payments are found, from the next sync on.
pub(crate) fn set_mode(mode: Mode) {
    if MODE.swap(mode as u8, Ordering::SeqCst) != mode as u8 {
        report(State::Pending);
    }
}

/// What the last search of this process came to.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub(crate) enum State {
    /// None finished yet.
    #[default]
    Pending,
    /// The server answered up to this block.
    SearchedTo(BlockHeight),
    /// The server gave no usable answer.
    Failed,
    /// The server and the full scan disagree about this many payments.
    Differs(u32),
}

static STATE: SyncMutex<State> = SyncMutex::new(State::Pending);

pub(crate) fn state() -> State {
    *STATE.lock().unwrap_or_else(PoisonError::into_inner)
}

fn report(state: State) {
    *STATE.lock().unwrap_or_else(PoisonError::into_inner) = state;
}

fn failed(error: &dyn std::fmt::Display) {
    log::warn!("sync: post-quantum payments were not looked up: {error}");
    report(State::Failed);
}

/// The server of devnet, which has no list of PIR servers to choose from.
const DEVNET_SERVER: &str = "https://nu9-pir.valargroup.org";
/// How long the server may stay silent, and how long one request may take.
const IDLE: Duration = Duration::from_secs(20);
const REQUEST: Duration = Duration::from_secs(60);
/// How long a query waits before each new attempt when the server is busy.
const BUSY: [Duration; 6] = [
    Duration::from_millis(100),
    Duration::from_millis(200),
    Duration::from_millis(400),
    Duration::from_millis(800),
    Duration::from_millis(1600),
    Duration::from_millis(3200),
];
/// How long the sync waits for a whole search. The next one goes on where it stopped.
const SEARCH: Duration = Duration::from_secs(90);
/// The same for a comparison, which nothing depends on, and the pause after one that failed.
const COMPARISON: Duration = Duration::from_secs(15);
const PAUSE: Duration = Duration::from_secs(600);

/// Requests on the route that the user chose. Dropping the search cancels them.
struct Routed(RoutedTransport<'static, fn() -> bool>);

impl Routed {
    fn new() -> Self {
        static NEVER: fn() -> bool = || false;
        Self(RoutedTransport::new(&NEVER))
    }
}

impl Transport for Routed {
    type Error = RoutedHttpError;

    async fn get(&self, url: &str, limit: usize) -> Result<Vec<u8>, Self::Error> {
        // A request is large, and everything that waits for it would hold it on the stack.
        Box::pin(self.0.bytes(Method::GET, url, vec![], limit, IDLE, REQUEST)).await
    }

    async fn post(&self, url: &str, body: Vec<u8>, limit: usize) -> Result<Vec<u8>, Self::Error> {
        let send = || {
            let body = body.clone();
            Box::pin(self.0.bytes(Method::POST, url, body, limit, IDLE, REQUEST))
        };
        while_busy(send).await
    }
}

/// Sends a query again while the server has no room for it. Other wallets share its limit, so even
/// one query at a time can be refused.
async fn while_busy<R, F>(mut send: impl FnMut() -> F) -> Result<R, RoutedHttpError>
where
    F: Future<Output = Result<R, RoutedHttpError>>,
{
    for pause in BUSY {
        match send().await {
            Err(RoutedHttpError::HttpStatus(429)) => tokio::time::sleep(pause).await,
            answer => return answer,
        }
    }
    send().await
}

/// What the server answered so far, for one wallet.
struct Lookups<T> {
    wallet: String,
    server: String,
    client: Client<T>,
    /// Up to where these accounts were compared with a full scan, without a difference.
    compared: Option<Compared>,
    /// When the last comparison failed.
    comparison_failed: Option<Instant>,
}

/// The accounts that a comparison covered, and the first block that it did not.
#[derive(Clone, Debug, PartialEq, Eq)]
struct Compared {
    accounts: BTreeSet<AccountUuid>,
    next: BlockHeight,
}

static LOOKUPS: Mutex<Option<Lookups<Routed>>> = Mutex::const_new(None);
/// Whether a scan refused something that the server returned.
static REFUSED: AtomicBool = AtomicBool::new(false);

impl Lookups<Routed> {
    /// Keeps what the server said before, unless it is another one or for another wallet.
    fn open(kept: Option<Self>, wallet: &str) -> Result<Self, String> {
        let server = client_origin(PirProduct::Discovery).unwrap_or_else(|| DEVNET_SERVER.into());
        let refused = REFUSED.swap(false, Ordering::SeqCst);
        if let Some(mut kept) = kept.filter(|k| k.wallet == wallet && k.server == server) {
            if refused {
                kept.client.forget();
            }
            return Ok(kept);
        }
        let network = hybrid_ironwood::Network::TESTNET;
        let client = Client::new(&server, Routed::new(), network).map_err(|e| e.to_string())?;
        Ok(Self {
            wallet: wallet.into(),
            server,
            client,
            compared: None,
            comparison_failed: None,
        })
    }
}

fn open_conn(wallet: &str) -> Result<rusqlite::Connection, String> {
    open_existing_wallet_raw_conn_with_timeout(wallet, WALLET_DB_BUSY_TIMEOUT)
}

fn wallet_error(error: SqliteClientError) -> SyncError {
    SyncError::db(format!("Look up post-quantum payments: {error}"))
}

/// The search of one sync in PIR mode.
pub(super) struct Search {
    answer: Option<DiscoveryAnswer>,
}

impl Search {
    /// Looks for payments in the blocks that were not searched, and queues those of them that were
    /// scanned already. Without a usable answer the sync goes on, since the wallet's other funds do
    /// not depend on this server.
    pub(super) async fn start(
        db: &mut WalletDatabase,
        wallet: &str,
        should_exit: &impl Fn() -> bool,
    ) -> Result<Self, SyncError> {
        let mut lookups = LOOKUPS.lock().await;
        let open = match Lookups::open(lookups.take(), wallet) {
            Ok(open) => open,
            Err(error) => {
                failed(&error);
                return Ok(Self { answer: None });
            }
        };
        let client = &mut lookups.insert(open).client;
        let answer = Self::ask(client, db, should_exit).await?;
        Ok(Self { answer })
    }

    async fn ask<T: Transport>(
        client: &mut Client<T>,
        db: &mut WalletDatabase,
        should_exit: &impl Fn() -> bool,
    ) -> Result<Option<DiscoveryAnswer>, SyncError>
    where
        Error<T::Error>: std::fmt::Display,
    {
        let network = hybrid_ironwood::Network::TESTNET;
        let Some(mut session) = DiscoverySession::resume(&*db, network).map_err(wallet_error)?
        else {
            report(State::Pending);
            return Ok(None);
        };
        let first = session.first();
        let find = tokio::time::timeout(SEARCH, client.find(&mut session.tags, first));
        let found = match unless_exiting(should_exit, find).await {
            Some(Ok(Ok(found))) => found,
            Some(Ok(Err(error))) => {
                failed(&error);
                return Ok(None);
            }
            Some(Err(_)) => {
                failed(&"the search took too long");
                return Ok(None);
            }
            None => return Ok(None),
        };
        let last = found.last.0;
        if last < first {
            // The server has nothing newer than what was searched before.
            report(State::SearchedTo(last));
            return Ok(None);
        }
        let answer = session.answered(found.last, found.outputs);
        let queued = with_wallet_db_write_lock("sync_engine.queue_discovery", || {
            db.queue_discovery(&answer).map_err(wallet_error)
        })?;
        if !queued {
            failed(&"the server follows another chain than the wallet");
            return Ok(None);
        }
        report(State::SearchedTo(last));
        Ok(Some(answer))
    }

    /// Whether blocks must be scanned with [`Self::scan`].
    pub(super) fn has_answer(&self) -> bool {
        self.answer.is_some()
    }

    /// Scans blocks without payloads, together with what the server found in them, and records
    /// that they were searched. If the answer does not fit the blocks, it scans them without it.
    pub(super) fn scan<P: Parameters + Send + 'static>(
        &mut self,
        network: &P,
        blocks: &MemoryBlockSource,
        db: &mut WalletDatabase,
        start: BlockHeight,
        from_state: &chain::ChainState,
        limit: usize,
    ) -> Result<chain::ScanSummary, ChainError<SqliteClientError, MemoryBlockSourceError>> {
        if let Some(answer) = self.answer.take() {
            let filled = answer.payloads().over(blocks);
            match scan_cached_blocks(network, &filled, db, start, from_state, limit) {
                Ok(summary) => {
                    // Otherwise the chain or the wallet's addresses changed: the next sync asks again.
                    if answer.record(db, blocks, start, limit)? {
                        self.answer = Some(answer);
                    } else {
                        report(State::Pending);
                    }
                    return Ok(summary);
                }
                Err(ChainError::Wallet(error)) => return Err(ChainError::Wallet(error)),
                Err(ChainError::BlockSource(SupplementalPayloadError::Source(error))) => {
                    return Err(ChainError::BlockSource(error))
                }
                Err(ChainError::Scan(error)) if error.is_continuity_error() => {
                    return Err(ChainError::Scan(error))
                }
                Err(error) => {
                    REFUSED.store(true, Ordering::SeqCst);
                    if let ChainError::BlockSource(SupplementalPayloadError::WrongChain {
                        ..
                    }) = error
                    {
                        // A reorg since the server answered. The next sync asks again.
                        report(State::Pending);
                    } else {
                        failed(&error);
                    }
                }
            }
        }
        scan_cached_blocks(network, blocks, db, start, from_state, limit)
    }
}

/// How many blocks below the tip to compare again, since a reorg can replace them.
const RECENT: u32 = 100;

/// Compares what the server knows with a wallet that just finished a full scan. It changes nothing
/// in the wallet, and a failure only shows in [`state`]. The next sync has to wait for it, so it is
/// short, and pauses after a failure. A difference stays reported until a comparison finds none.
pub(super) async fn compare(
    db: &WalletDatabase,
    network: WalletNetwork,
    wallet: &str,
    should_exit: &impl Fn() -> bool,
) {
    let mut lookups = LOOKUPS.lock().await;
    let result = match Lookups::open(lookups.take(), wallet) {
        Ok(open) => {
            let open = lookups.insert(open);
            if open
                .comparison_failed
                .is_some_and(|at| at.elapsed() < PAUSE)
            {
                report_comparison(State::Failed);
                return;
            }
            let work = compare_with(&mut open.client, db, network, wallet, &mut open.compared);
            let result =
                match unless_exiting(should_exit, tokio::time::timeout(COMPARISON, work)).await {
                    Some(Ok(result)) => result.map(report_comparison),
                    Some(Err(_)) => Err("the comparison took too long".into()),
                    None => Ok(()),
                };
            open.comparison_failed = result.is_err().then(Instant::now);
            result
        }
        Err(error) => Err(error),
    };
    if let Err(error) = result {
        log::warn!("sync: post-quantum payments were not compared: {error}");
        report_comparison(State::Failed);
    }
}

/// A comparison that came to nothing does not hide a difference that an earlier one found.
fn report_comparison(result: State) {
    let inconclusive = matches!(result, State::Pending | State::Failed);
    if !(inconclusive && matches!(state(), State::Differs(..))) {
        report(result);
    }
}

/// What the comparison came to. It is pending if the server has no block to compare. `compared` only
/// moves on without a difference, so the next comparison finds the same difference again.
async fn compare_with<T: Transport>(
    client: &mut Client<T>,
    db: &WalletDatabase,
    network: WalletNetwork,
    wallet: &str,
    compared: &mut Option<Compared>,
) -> Result<State, String>
where
    Error<T::Error>: std::fmt::Display,
{
    let text = |e: SqliteClientError| e.to_string();
    let (Some(tip), Some(birthday), Some(activation)) = (
        db.chain_height().map_err(text)?,
        db.get_wallet_birthday().map_err(text)?,
        network.activation_height(NetworkUpgrade::Nu9),
    ) else {
        return Ok(State::Pending);
    };
    let keys = db.get_switched_ironwood_keys().map_err(text)?;
    let ids: BTreeSet<_> = keys.into_keys().collect();
    if ids.is_empty() {
        // Nothing is left that an earlier difference could be about.
        report(State::Pending);
        return Ok(State::Pending);
    }
    // An account that was added since can have payments in blocks that were compared without it.
    let start = birthday.max(activation);
    let first = compared
        .as_ref()
        .filter(|compared| compared.accounts == ids)
        .map_or(start, |compared| compared.next.min(tip - RECENT).max(start));

    let network = hybrid_ironwood::Network::TESTNET;
    let mut tags = DiscoverySession::from_block(db, network, first)
        .map_err(text)?
        .tags;
    let found = client.find(&mut tags, first).await;
    let found = found.map_err(|e| e.to_string())?;
    let (last, hash) = found.last;
    if last < first || db.get_block_hash(last).map_err(text)? != Some(hash) {
        return Ok(State::Pending);
    }

    let Differences { missing, unknown } =
        differences(db, wallet, &tags.lookups(), first..=last, &found.outputs)?;
    if unknown + missing > 0 {
        log::warn!(
            "sync: to block {last}, the lookup server lacks {missing} payment(s) that the scan \
             found, and has {unknown} that the scan did not find"
        );
        return Ok(State::Differs(unknown + missing));
    }
    *compared = Some(Compared {
        accounts: ids,
        next: last + 1,
    });
    Ok(State::SearchedTo(last))
}

/// How many payments only one side knows.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
struct Differences {
    /// Those that the scan found and the server lacks.
    missing: u32,
    /// Those that the server has and the scan did not find.
    unknown: u32,
}

/// Compares the payments that the wallet has in `blocks` with what the server found there.
/// `expected` are the tags that the wallet looked up. The server can't know a payment without one.
fn differences(
    db: &WalletDatabase,
    wallet: &str,
    expected: &BTreeSet<Lookup>,
    blocks: RangeInclusive<BlockHeight>,
    found: &[TaggedOutput],
) -> Result<Differences, String> {
    // The payments that the scan found and the server should have, since they have a tag that the
    // wallet expects. Senders that were not asked for a tag use another one.
    let mut scanned = BTreeSet::new();
    let known = db.discovered_transactions(*blocks.end() + 1);
    for (height, tx) in known.map_err(|e| e.to_string())? {
        if !blocks.contains(&height) {
            continue;
        }
        let outputs = tx.ironwood_join_splits.iter().flat_map(|j| &j.outputs);
        for (output, compact) in outputs.enumerate() {
            let payload = compact.opaque_payload.clone().try_into();
            if payload.is_ok_and(|p| expected.contains(&tags::lookup(&tags::tag(&p)))) {
                scanned.insert((u32::from(height), tx.index, output));
            }
        }
    }
    let conn = open_conn(wallet)?;
    let mut stored = conn
        .prepare(
            "SELECT EXISTS (SELECT 1 FROM ironwood_received_notes n
                JOIN transactions t ON t.id_tx = n.transaction_id
                WHERE t.mined_height = ?1 AND t.tx_index = ?2 AND n.action_index = ?3)",
        )
        .map_err(|e| e.to_string())?;
    let mut unknown = 0;
    for output in found {
        let at = (
            u32::from(output.height),
            output.tx_index,
            output.output_index,
        );
        let known = stored
            .query_row(rusqlite::params![at.0, at.1 as i64, at.2 as i64], |row| {
                row.get::<_, bool>(0)
            })
            .map_err(|e| e.to_string())?;
        unknown += u32::from(!known);
        scanned.remove(&at);
    }
    Ok(Differences {
        missing: scanned.len() as u32,
        unknown,
    })
}

/// Notes for each new account whether it was restored, once the wallet learns the tip and before it
/// scans. This is decided once: an account keeps the first answer.
///
/// The seed of a restored account may have been in use before. A search by tag does not show all of
/// that, so in PIR mode the wallet library then lets it send only after a full scan to this height
/// and [`RESTORE_SCAN_MARGIN`] further. An account whose birthday is within that margin counts as
/// new, since the app starts a new wallet at the tip.
pub(super) fn note_restore(
    network: WalletNetwork,
    wallet: &str,
    tip: BlockHeight,
) -> Result<(), SyncError> {
    // Also before the activation, or an account from then would look restored later.
    if network != WalletNetwork::Test || network.activation_height(NetworkUpgrade::Nu9).is_none() {
        return Ok(());
    }
    with_wallet_db_write_lock("sync_engine.note_restore", || {
        let mut conn = open_conn(wallet).map_err(SyncError::db)?;
        note_restore_in(&mut conn, tip)
            .map_err(|e| SyncError::db(format!("Note the height of a restore: {e}")))
    })
}

/// Full payloads are required to reconstruct payments sent before a restore.
/// Keep the future part of the margin too, since the tip can advance during a sync.
#[derive(Default)]
pub(super) struct RestoreWindows(Vec<Range<BlockHeight>>);

impl RestoreWindows {
    pub(super) fn prepare(
        network: WalletNetwork,
        wallet: &str,
        db: &mut WalletDatabase,
    ) -> Result<Self, SyncError> {
        let Some(activation) = network.activation_height(NetworkUpgrade::Nu9) else {
            return Ok(Self::default());
        };
        with_wallet_db_write_lock("sync_engine.restore_windows", || {
            let conn = open_conn(wallet).map_err(SyncError::db)?;
            let (windows, missing) = Self::read(&conn, activation)
                .map_err(|e| SyncError::db(format!("Read restore history: {e}")))?;
            if let Some(ranges) = nonempty::NonEmpty::from_vec(missing) {
                db.queue_rescans(
                    ranges,
                    zcash_client_backend::data_api::scanning::ScanPriority::Historic,
                )
                .map_err(|e| SyncError::db(format!("Queue restore history: {e}")))?;
            }
            Ok(windows)
        })
    }

    fn read(
        conn: &rusqlite::Connection,
        activation: BlockHeight,
    ) -> rusqlite::Result<(Self, Vec<Range<BlockHeight>>)> {
        let mut accounts = conn.prepare(
            "SELECT birthday_height, recover_until_height FROM accounts
             WHERE recover_until_height IS NOT NULL ORDER BY birthday_height",
        )?;
        let mut windows = Self::default();
        for row in
            accounts.query_map([], |row| Ok((row.get::<_, u32>(0)?, row.get::<_, u32>(1)?)))?
        {
            let (birthday, restored) = row?;
            let start = activation.max(birthday.into());
            let end = BlockHeight::from(restored.saturating_add(RESTORE_SCAN_MARGIN));
            if start >= end {
                continue;
            }
            if let Some(last) = windows.0.last_mut().filter(|last| last.end >= start) {
                last.end = last.end.max(end);
            } else {
                windows.0.push(start..end);
            }
        }

        // New blocks already have scan work. Reopen only previously read blocks
        // without a full scan of the same hash, including successful PIR lookups.
        let mut gaps = conn.prepare(
            "SELECT b.height FROM blocks b WHERE b.height >= ?1 AND b.height < ?2
             AND NOT EXISTS (SELECT 1 FROM hybrid_scanned_blocks h
                             WHERE h.height = b.height AND h.block_hash = b.hash)
             ORDER BY b.height",
        )?;
        let mut missing: Vec<Range<BlockHeight>> = Vec::new();
        for window in &windows.0 {
            let bounds = [u32::from(window.start), u32::from(window.end)];
            for height in gaps.query_map(bounds, |row| row.get::<_, u32>(0))? {
                let height = BlockHeight::from(height?);
                if let Some(last) = missing.last_mut().filter(|last| last.end == height) {
                    last.end = height + 1;
                } else {
                    missing.push(height..height + 1);
                }
            }
        }
        Ok((windows, missing))
    }

    /// Keep the current download and its prefetch on one side of a policy change.
    pub(super) fn batch(&self, start: BlockHeight, end: BlockHeight) -> (bool, BlockHeight) {
        for window in &self.0 {
            if start < window.start {
                return (false, end.min(window.start));
            }
            if start < window.end {
                return (true, end.min(window.end));
            }
        }
        (false, end)
    }
}

fn note_restore_in(conn: &mut rusqlite::Connection, tip: BlockHeight) -> rusqlite::Result<()> {
    let tx = conn.transaction()?;
    tx.execute_batch(
        "CREATE TABLE IF NOT EXISTS ext_vizor_restore_checks (account_uuid BLOB PRIMARY KEY)",
    )?;
    tx.execute(
        "UPDATE accounts SET recover_until_height = ?1
         WHERE recover_until_height IS NULL AND birthday_height + ?2 < ?1
         AND uuid NOT IN (SELECT account_uuid FROM ext_vizor_restore_checks)",
        [u32::from(tip) + 1, RESTORE_SCAN_MARGIN],
    )?;
    tx.execute(
        "INSERT OR IGNORE INTO ext_vizor_restore_checks SELECT uuid FROM accounts",
        [],
    )?;
    // Forget deleted accounts.
    tx.execute(
        "DELETE FROM ext_vizor_restore_checks
         WHERE account_uuid NOT IN (SELECT uuid FROM accounts)",
        [],
    )?;
    tx.commit()
}

/// Whether asking a server for this transaction by its ID would show that a payment which a private
/// search found belongs to the wallet. `context` is what the wallet has of it.
///
/// After a reorg a found payment is no longer mined and has lost the block data that tells it from
/// others. This then holds back every payment to the wallet. It does not hold back what the wallet
/// sent itself, which a restored wallet must read, nor transactions that only fund a transparent
/// input.
pub(super) fn withholds_lookup(
    mode: Mode,
    wallet: &str,
    txid: TxId,
    context: &EnhancementContext,
) -> Result<bool, SyncError> {
    if mode.scans() || (context.compact.is_none() && context.mined.is_some()) {
        return Ok(false);
    }
    let conn = open_conn(wallet).map_err(SyncError::db)?;
    let (received, sent): (bool, bool) = conn
        .query_row(
            "SELECT
                EXISTS (SELECT 1 FROM ironwood_received_notes n
                    JOIN transactions t ON t.id_tx = n.transaction_id WHERE t.txid = ?1),
                EXISTS (SELECT 1 FROM ironwood_received_note_spends s
                    JOIN transactions t ON t.id_tx = s.transaction_id WHERE t.txid = ?1)",
            [txid.as_ref()],
            |row| Ok((row.get(0)?, row.get(1)?)),
        )
        .map_err(|e| SyncError::db(format!("Read what a payment is to the wallet: {e}")))?;
    Ok(!sent && (received || context.compact.is_some()))
}

#[cfg(test)]
mod devnet;
#[cfg(test)]
mod tests;
