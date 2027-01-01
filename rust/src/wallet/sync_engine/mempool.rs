//! Background observer for lightwalletd's `GetMempoolStream`.
//!
//! The block-scan loop in `sync_engine::mod` catches wallet-related
//! transactions at the granularity of a block batch — fast enough
//! for most flows, but always *after* the tx has been mined. This
//! observer closes that gap for wallet-relevant mempool traffic:
//! already-known outbound transactions are confirmed as propagated,
//! and new inbound shielded transactions are trial-decrypted and
//! stored as unmined wallet transactions before the next block.
//!
//! Design choices:
//!
//!   * **Parallel to sync, not inside it.** The observer runs as an
//!     independent tokio task with its own lifecycle, matching the
//!     `startObservingMempool()` coroutine in
//!     zcash-android-wallet-sdk's `CompactBlockProcessor.kt`. This
//!     means the sync loop's progress isn't held up by mempool
//!     traffic, and the observer can keep running across sync
//!     iterations.
//!
//!   * **Dedicated lwd channel.** We never share the sync loop's
//!     gRPC client — long-running bidi streams don't play well with
//!     a channel that is simultaneously driving unary / server-
//!     streaming calls for compact blocks. Each reconnect opens a
//!     fresh channel via [`super::open_lwd_channel`], which also
//!     means we inherit the same TLS transport the scan loop uses.
//!
//!   * **Write only after a wallet hit.** The hot path parses the
//!     txid, skips wallet-relevant txs already emitted in this
//!     observer session, and checks for existing unmined wallet rows.
//!     Unknown txs go through read-only trial decryption first; a
//!     negative match is cached only briefly so a tx first observed
//!     before local wallet persistence can be re-evaluated soon after.
//!     Already-known txs are also trial-decrypted once so
//!     wallet-internal sends can discover recipient accounts in the
//!     same DB. Only txs that add wallet relevance call
//!     `decrypt_and_store_transaction`. That keeps SQLite write
//!     contention proportional to wallet relevance instead of global
//!     mempool volume.
//!
//!   * **Reconnect semantics match the SDK.** lightwalletd closes
//!     the stream every time a new block is mined — normal EOF,
//!     not an error. We treat that as "sleep 1s, reconnect", and
//!     pass the end on through `on_block_event` so Dart can check the
//!     tip at once instead of at its next poll. Real
//!     errors use a 1s / 30s backoff ladder (first failure: 1s,
//!     subsequent consecutive failures: 30s). A received tx, a clean
//!     EOF, or a quiet start resets the counter. Accepting a stream
//!     alone leaves it intact, so a server that accepts every stream
//!     and then errors it still climbs to 30s.
//!     Cancel is checked inside the sleep so we don't block
//!     `stop_mempool_observer()` for 30s.
//!
//!   * **Allow time for response headers.** lightwalletd v0.6.1 and
//!     v0.6.3 can withhold headers until the first transaction or the
//!     next block. After three block spacings without headers, retry
//!     after 1s with the error ladder reset.

use std::collections::{BTreeSet, HashMap, HashSet, VecDeque};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Arc;
use std::time::{Duration, Instant};

use tonic::transport::Channel;
use zcash_client_backend::{
    data_api::WalletRead,
    proto::service::{compact_tx_streamer_client::CompactTxStreamerClient, RawTransaction},
};
use zcash_primitives::transaction::Transaction;
use zcash_protocol::consensus::{BlockHeight, BranchId};

use crate::wallet::network::WalletNetwork;

use super::lwd::start_mempool_stream;
use super::open_lwd_channel;

pub(crate) enum MempoolBlockEvent {
    StreamEnded,
    TipAdvanced(u32),
}

/// Event emitted by [`run_mempool_observer`] for every wallet-relevant
/// transaction arriving on the mempool stream that we can parse.
///
/// `matched` is `true` when the txid is wallet-relevant: either it
/// was already present in the wallet DB as unmined, or the observer
/// decrypted and stored a new inbound shielded transaction.
#[derive(Clone, Debug)]
pub struct MempoolTxEvent {
    /// Lower-case hex of the txid (stable across consumers).
    pub txid_hex: String,
    /// Account UUIDs that this tx currently maps to in the wallet.
    /// Empty means the event is wallet-relevant but not account-scoped
    /// enough for the Rust side to tell Dart which active account to
    /// refresh. Dart keeps the pre-existing "refresh active account"
    /// behavior in that case.
    pub account_uuids: Vec<String>,
    /// Whether the tx was wallet-relevant enough to emit. The observer
    /// currently emits only matched events; the field stays in the API
    /// as a defensive guard for consumers.
    pub matched: bool,
}

struct TxidSeenCache {
    max_len: usize,
    order: VecDeque<Vec<u8>>,
    entries: HashSet<Vec<u8>>,
}

impl TxidSeenCache {
    fn new(max_len: usize) -> Self {
        Self {
            max_len,
            order: VecDeque::new(),
            entries: HashSet::new(),
        }
    }

    fn contains(&self, txid_bytes: &[u8]) -> bool {
        self.entries.contains(txid_bytes)
    }

    fn insert(&mut self, txid_bytes: Vec<u8>) {
        if self.max_len == 0 || !self.entries.insert(txid_bytes.clone()) {
            return;
        }

        self.order.push_back(txid_bytes);
        while self.order.len() > self.max_len {
            if let Some(oldest) = self.order.pop_front() {
                self.entries.remove(&oldest);
            }
        }
    }
}

struct TxidTtlCache {
    max_len: usize,
    ttl: Duration,
    order: VecDeque<Vec<u8>>,
    entries: HashMap<Vec<u8>, Instant>,
}

impl TxidTtlCache {
    fn new(max_len: usize, ttl: Duration) -> Self {
        Self {
            max_len,
            ttl,
            order: VecDeque::new(),
            entries: HashMap::new(),
        }
    }

    fn contains_unexpired(&mut self, txid_bytes: &[u8], now: Instant) -> bool {
        self.prune_expired(now);

        match self.entries.get(txid_bytes).copied() {
            Some(expires_at) if expires_at > now => true,
            Some(_) => {
                self.entries.remove(txid_bytes);
                false
            }
            None => false,
        }
    }

    fn insert(&mut self, txid_bytes: Vec<u8>, now: Instant) {
        if self.max_len == 0 {
            return;
        }

        self.prune_expired(now);
        let expires_at = now + self.ttl;
        if self
            .entries
            .insert(txid_bytes.clone(), expires_at)
            .is_none()
        {
            self.order.push_back(txid_bytes);
        }

        while self.order.len() > self.max_len {
            if let Some(oldest) = self.order.pop_front() {
                self.entries.remove(&oldest);
            }
        }
    }

    fn prune_expired(&mut self, now: Instant) {
        while let Some(txid_bytes) = self.order.front() {
            let expired = self
                .entries
                .get(txid_bytes)
                .map(|expires_at| *expires_at <= now)
                .unwrap_or(true);
            if !expired {
                break;
            }

            if let Some(oldest) = self.order.pop_front() {
                self.entries.remove(&oldest);
            }
        }
    }
}

const STATS_LOG_INTERVAL: Duration = Duration::from_secs(30);
const UNMATCHED_TXID_TTL: Duration = Duration::from_secs(10);

#[derive(Debug)]
struct MempoolObserverStats {
    window_started_at: Instant,
    tx_count: u64,
    tx_bytes: u64,
    seen_skip: u64,
    parse_fail: u64,
    pending_lookup_fail: u64,
    known_pending_hit: u64,
    trial_decrypt_count: u64,
    trial_decrypt_hit: u64,
    trial_decrypt_fail: u64,
    trial_decrypt_total: Duration,
    trial_decrypt_max: Duration,
    store_ok: u64,
    store_fail: u64,
    store_total: Duration,
    store_max: Duration,
    stream_connects: u64,
    stream_eofs: u64,
    stream_errors: u64,
    stream_quiet: u64,
}

#[derive(Debug, Default)]
struct KnownPendingTx {
    /// True when `transactions` already has this txid as unmined.
    /// `account_uuids` can still be empty if `v_transactions` has not
    /// projected account rows yet; the caller intentionally falls back
    /// to an active-account refresh in that transient case.
    matched: bool,
    account_uuids: Vec<String>,
}

impl MempoolObserverStats {
    fn new(now: Instant) -> Self {
        Self {
            window_started_at: now,
            tx_count: 0,
            tx_bytes: 0,
            seen_skip: 0,
            parse_fail: 0,
            pending_lookup_fail: 0,
            known_pending_hit: 0,
            trial_decrypt_count: 0,
            trial_decrypt_hit: 0,
            trial_decrypt_fail: 0,
            trial_decrypt_total: Duration::ZERO,
            trial_decrypt_max: Duration::ZERO,
            store_ok: 0,
            store_fail: 0,
            store_total: Duration::ZERO,
            store_max: Duration::ZERO,
            stream_connects: 0,
            stream_eofs: 0,
            stream_errors: 0,
            stream_quiet: 0,
        }
    }

    fn record_tx(&mut self, bytes: usize) {
        self.tx_count += 1;
        self.tx_bytes = self.tx_bytes.saturating_add(bytes as u64);
    }

    fn record_seen_skip(&mut self) {
        self.seen_skip += 1;
    }

    fn record_parse_fail(&mut self) {
        self.parse_fail += 1;
    }

    fn record_pending_lookup_fail(&mut self) {
        self.pending_lookup_fail += 1;
    }

    fn record_known_pending_hit(&mut self) {
        self.known_pending_hit += 1;
    }

    fn record_trial_decrypt(&mut self, duration: Duration, hit: bool) {
        self.trial_decrypt_count += 1;
        if hit {
            self.trial_decrypt_hit += 1;
        }
        self.trial_decrypt_total += duration;
        self.trial_decrypt_max = self.trial_decrypt_max.max(duration);
    }

    fn record_trial_decrypt_fail(&mut self, duration: Duration) {
        self.trial_decrypt_fail += 1;
        self.record_trial_decrypt(duration, false);
    }

    fn record_store(&mut self, duration: Duration, ok: bool) {
        if ok {
            self.store_ok += 1;
        } else {
            self.store_fail += 1;
        }
        self.store_total += duration;
        self.store_max = self.store_max.max(duration);
    }

    fn record_stream_connect(&mut self) {
        self.stream_connects += 1;
    }

    fn record_stream_eof(&mut self) {
        self.stream_eofs += 1;
    }

    fn record_stream_error(&mut self) {
        self.stream_errors += 1;
    }

    fn record_stream_quiet(&mut self) {
        self.stream_quiet += 1;
    }

    fn take_summary_if_due(&mut self, now: Instant) -> Option<String> {
        let elapsed = now.duration_since(self.window_started_at);
        if elapsed < STATS_LOG_INTERVAL {
            return None;
        }

        let line = self.summary_line(elapsed);
        *self = Self::new(now);
        line
    }

    fn summary_line(&self, elapsed: Duration) -> Option<String> {
        if !self.has_activity() {
            return None;
        }

        let store_count = self.store_ok + self.store_fail;
        Some(format!(
            "mempool: stats {}s tx={} bytes={} seen_skip={} known_hit={} \
             decrypt={} decrypt_hit={} decrypt_fail={} decrypt_avg={:.1}ms \
             decrypt_max={:.1}ms store_ok={} store_fail={} store_avg={:.1}ms \
             store_max={:.1}ms parse_fail={} pending_lookup_fail={} \
             stream_connect={} stream_eof={} stream_error={} stream_quiet={}",
            elapsed.as_secs(),
            self.tx_count,
            self.tx_bytes,
            self.seen_skip,
            self.known_pending_hit,
            self.trial_decrypt_count,
            self.trial_decrypt_hit,
            self.trial_decrypt_fail,
            average_ms(self.trial_decrypt_total, self.trial_decrypt_count),
            duration_ms(self.trial_decrypt_max),
            self.store_ok,
            self.store_fail,
            average_ms(self.store_total, store_count),
            duration_ms(self.store_max),
            self.parse_fail,
            self.pending_lookup_fail,
            self.stream_connects,
            self.stream_eofs,
            self.stream_errors,
            self.stream_quiet,
        ))
    }

    fn has_activity(&self) -> bool {
        self.tx_count > 0
            || self.stream_connects > 0
            || self.stream_eofs > 0
            || self.stream_errors > 0
            || self.stream_quiet > 0
    }
}

fn duration_ms(duration: Duration) -> f64 {
    duration.as_secs_f64() * 1000.0
}

fn average_ms(total: Duration, count: u64) -> f64 {
    if count == 0 {
        0.0
    } else {
        duration_ms(total) / count as f64
    }
}

/// Run the mempool observer until `cancel` is set.
///
/// This is an infinite-retry loop. Every iteration:
///
///   1. Opens a fresh lwd channel (plain TLS).
///   2. Reads the tip, starts a `GetMempoolStream` RPC, and reads the
///      tip again once the server accepts it.
///   3. Consumes incoming [`RawTransaction`]s until the stream
///      closes or errors out.
///   4. Sleeps according to the backoff ladder, then loops.
///
/// Returns `Ok(())` when `cancel` is set. Returns `Err(_)` only
/// for unrecoverable setup errors (network type, etc.) that the
/// outer task can't do anything about — network / gRPC failures
/// are handled inside the retry loop and never surface as `Err`.
///
/// `emit` is called once per successfully-parsed mempool tx. The
/// closure runs on the tokio task driving this observer, so any
/// heavy work inside `emit` blocks the next mempool tx from being
/// processed; the Dart-facing FRB wrapper forwards to a
/// `StreamSink` which is effectively a non-blocking push.
///
/// `on_block_event` reports clean stream ends and tip advances observed on reconnect.
pub(crate) async fn run_mempool_observer<F, B>(
    db_path: String,
    network: WalletNetwork,
    lightwalletd_url: String,
    cancel: Arc<AtomicBool>,
    emit: F,
    on_block_event: B,
) -> Result<(), String>
where
    F: Fn(MempoolTxEvent) + Send + Sync,
    B: Fn(MempoolBlockEvent) + Send + Sync,
{
    observe_mempool(
        db_path,
        network,
        lightwalletd_url,
        cancel,
        emit,
        on_block_event,
        |tip| quiet_stream_bound(network, tip),
    )
    .await
}

async fn observe_mempool<F, B, Q>(
    db_path: String,
    network: WalletNetwork,
    lightwalletd_url: String,
    cancel: Arc<AtomicBool>,
    emit: F,
    on_block_event: B,
    quiet_bound: Q,
) -> Result<(), String>
where
    F: Fn(MempoolTxEvent) + Send + Sync,
    B: Fn(MempoolBlockEvent) + Send + Sync,
    Q: Fn(BlockHeight) -> Duration,
{
    let mut observed_tip = ObservedTip::default();
    let mut backoff = ReconnectBackoff::default();
    let mut seen_cache = TxidSeenCache::new(2048);
    let mut unmatched_cache = TxidTtlCache::new(2048, UNMATCHED_TXID_TTL);
    let mut stats = MempoolObserverStats::new(Instant::now());

    loop {
        if cancel.load(Ordering::Relaxed) {
            log::info!("mempool: observer cancelled");
            return Ok(());
        }

        // Open a fresh lwd channel for this stream attempt.
        //
        // Wrapped in `tokio::select!` with the cancel poll so a
        // `stop_mempool_observer()` arriving while we're blocked
        // on a TLS handshake / gRPC connect preempts
        // the wait within ~100ms instead of stalling until the
        // network operation returns. Without this, `restartSync`'s
        // 5s ceiling can expire before the old observer releases
        // (Codex 4th-round finding 1).
        let tip_scope = super::TipRequestScope::capture();
        let channel_result = tokio::select! {
            biased;
            _ = watch_for_cancel(&cancel) => {
                log::info!("mempool: observer cancelled during channel open");
                return Ok(());
            }
            r = open_lwd_channel(&lightwalletd_url) => r,
        };
        let mut client = match channel_result {
            Ok(pair) => pair,
            Err(e) => {
                log::warn!("mempool: open_lwd_channel failed: {e}");
                sleep_respecting_cancel(backoff.record_error(), &cancel).await;
                continue;
            }
        };

        let chain_tip_height = match refresh_observer_tip(
            &mut client,
            &db_path,
            network,
            &lightwalletd_url,
            tip_scope,
            &cancel,
            None,
        )
        .await
        {
            None => {
                log::info!("mempool: observer cancelled during tip refresh");
                return Ok(());
            }
            Some(Ok(height)) => height,
            Some(Err(e)) => {
                log::warn!("mempool: tip refresh before stream failed: {e}");
                sleep_respecting_cancel(backoff.record_error(), &cancel).await;
                continue;
            }
        };

        // A second block can arrive after EOF but before the next subscription.
        if observed_tip.advanced(chain_tip_height) {
            on_block_event(MempoolBlockEvent::TipAdvanced(u32::from(chain_tip_height)));
        }

        // Both a healthy empty mempool and a stalled request can delay
        // headers. Give the server time to reach a block boundary.
        let quiet = quiet_bound(chain_tip_height);
        let stream_result = tokio::select! {
            biased;
            _ = watch_for_cancel(&cancel) => {
                log::info!("mempool: observer cancelled during stream start");
                return Ok(());
            }
            r = tokio::time::timeout(quiet, start_mempool_stream(&mut client)) => r,
        };
        let mut stream = match stream_result {
            Ok(Ok(s)) => s,
            Ok(Err(e)) => {
                log::warn!("mempool: start_mempool_stream failed: {e}");
                sleep_respecting_cancel(backoff.record_error(), &cancel).await;
                continue;
            }
            Err(_) => {
                log::debug!("mempool: quiet stream start, reconnecting");
                stats.record_stream_quiet();
                log_stats_if_due(&mut stats);
                sleep_respecting_cancel(backoff.record_quiet(), &cancel).await;
                continue;
            }
        };

        // lightwalletd ends a stream only for blocks it notices after the
        // stream registered, which precedes the response. Read the tip again
        // for a block that another subscriber's refresh noticed in between.
        let chain_tip_height = match refresh_observer_tip(
            &mut client,
            &db_path,
            network,
            &lightwalletd_url,
            tip_scope,
            &cancel,
            Some(chain_tip_height),
        )
        .await
        {
            None => {
                log::info!("mempool: observer cancelled during tip recheck");
                return Ok(());
            }
            Some(Ok(height)) => {
                if observed_tip.advanced(height) {
                    on_block_event(MempoolBlockEvent::TipAdvanced(u32::from(height)));
                }
                height
            }
            // Keep the accepted stream; the periodic poll still finds the block.
            Some(Err(e)) => {
                log::warn!("mempool: tip recheck after stream start failed: {e}");
                chain_tip_height
            }
        };

        log::info!("mempool: observer connected");
        stats.record_stream_connect();
        log_stats_if_due(&mut stats);
        // Deliberately no backoff reset here: an accepted stream is
        // not yet a healthy one. Resetting on accept would pin a
        // server that accepts and then immediately errors every
        // stream to the 1s first-failure tier forever.

        // Consume the stream until EOF, error, or cancel.
        //
        // The naive version of this loop — `loop { if cancel { bail }
        // else stream.message().await }` — only notices a cancel
        // *between* stream messages. In practice lightwalletd
        // closes the mempool stream only when a new block is
        // mined, which on Zcash mainnet is ~75s per block. That
        // means a `stop_mempool_observer()` call can take up to
        // ~75s to actually take effect while we're blocked inside
        // `stream.message().await`, and the Dart-side 5s wait
        // loop in `restartSync` times out long before the
        // observer actually releases. The next `startSync` then
        // sees the old observer still running and skips starting
        // a new one — the exact regression Codex 3rd-round review
        // flagged.
        //
        // `tokio::select!` fixes this: we race the gRPC read
        // against a 100ms cancel poll, and when the cancel poll
        // wins we drop the in-flight `message()` future. Dropping
        // a tonic streaming future cancels the underlying HTTP/2
        // read, so teardown is bounded by the poll cadence rather
        // than by the server's next block boundary.
        let stream_exit = loop {
            tokio::select! {
                // Bias toward the cancel branch so a cancel that
                // fires while `message()` is already ready still
                // takes priority. This avoids consuming one more
                // mempool tx after the user pressed stop.
                biased;
                _ = watch_for_cancel(&cancel) => {
                    log::info!("mempool: observer cancelled mid-stream");
                    return Ok(());
                }
                msg = stream.message() => {
                    match msg {
                        Ok(Some(raw_tx)) => {
                            backoff.record_progress();
                            handle_mempool_tx(
                                &db_path,
                                network,
                                chain_tip_height,
                                &mut seen_cache,
                                &mut unmatched_cache,
                                &mut stats,
                                &raw_tx,
                                &emit,
                            );
                            log_stats_if_due(&mut stats);
                        }
                        Ok(None) => {
                            // Clean EOF. lightwalletd documents this
                            // as the normal case when a new block is
                            // mined (see the comment on
                            // `start_mempool_stream`). Reconnect
                            // without bumping the error counter.
                            log::debug!(
                                "mempool: stream closed by server (new block?)"
                            );
                            stats.record_stream_eof();
                            on_block_event(MempoolBlockEvent::StreamEnded);
                            break StreamExit::CleanEof;
                        }
                        Err(e) => {
                            log::warn!("mempool: stream error: {e}");
                            stats.record_stream_error();
                            break StreamExit::Error;
                        }
                    }
                }
            }
        };

        // Drop the stream before the reconnect sleep so the old
        // HTTP/2 read is torn down promptly. (The select arm that
        // broke us out already cancelled the in-flight `message`,
        // but the `Streaming<T>` value itself still holds the
        // tonic channel state; letting it live through the sleep
        // would keep the server-side subscription alive a bit
        // longer than necessary.)
        drop(stream);

        // Choose reconnect delay based on why we broke out:
        //
        //   * CleanEof (new block mined, server closed stream):
        //     normal event, sleep 1s and reconnect. Reset the
        //     error counter so a subsequent real error still gets
        //     the "first failure = 1s" ramp.
        //
        //   * Error (tonic / HTTP/2 failure on the stream): apply
        //     the same 1s/30s backoff ladder as the channel-open
        //     and stream-start error paths. The counter was reset
        //     only if this stream delivered a tx, so repeated
        //     accept-then-fail streams keep climbing the ladder.
        //
        // Before this fix, both branches unconditionally slept 1s,
        // so a server that accepted the stream but immediately
        // errored it caused a tight 1s reconnect loop forever
        // (Codex 4th-round finding 2).
        let reconnect_delay = match stream_exit {
            StreamExit::CleanEof => backoff.record_clean_eof(),
            StreamExit::Error => backoff.record_error(),
        };
        log_stats_if_due(&mut stats);
        sleep_respecting_cancel(reconnect_delay, &cancel).await;
    }
}

/// Why the inner `tokio::select!` loop broke out of its stream
/// consumption. Used only for its symbol — the outer loop
/// currently treats clean EOF and tonic errors identically
/// (reconnect with 1s backoff for EOF, 1s/30s ladder for errors
/// is governed by `ReconnectBackoff` instead), but keeping
/// the enum makes future "EOF is normal / error backs off more
/// aggressively" tweaks a local change instead of a signature
/// churn.
enum StreamExit {
    CleanEof,
    Error,
}

/// The last tip this observer read. The first read belongs to the sync
/// that starts the observer, so only a later, higher read is an advance.
#[derive(Default)]
struct ObservedTip(Option<BlockHeight>);

impl ObservedTip {
    fn advanced(&mut self, height: BlockHeight) -> bool {
        self.0
            .replace(height)
            .is_some_and(|previous| height > previous)
    }
}

/// How long the observer waits for mempool stream response headers:
/// three block spacings at `tip`, 75 s from NU7 and 225 s before it.
fn quiet_stream_bound(network: WalletNetwork, tip: BlockHeight) -> Duration {
    use crate::wallet::block_times::{NU7_BLOCK_SECONDS, PRE_NU7_BLOCK_SECONDS};
    use zcash_protocol::consensus::{NetworkUpgrade, Parameters};
    let spacing = if network.is_nu_active(NetworkUpgrade::Nu7, tip) {
        NU7_BLOCK_SECONDS
    } else {
        PRE_NU7_BLOCK_SECONDS
    };
    Duration::from_secs(3 * u64::from(spacing))
}

/// Reads the network tip and records it as the wallet DB chain tip, or
/// returns `None` when cancelled. Mempool decryption treats unmined
/// transactions as being at chain_tip + 1 for ZIP-212 enforcement, and the
/// store path in librustzcash independently reads the wallet DB chain
/// height. Recording it keeps both on the same network tip even while
/// foreground sync is still catching up from an older birthday. A height
/// equal to `recorded` skips the write, which waits on the wallet write lock.
async fn refresh_observer_tip(
    client: &mut CompactTxStreamerClient<Channel>,
    db_path: &str,
    network: WalletNetwork,
    lightwalletd_url: &str,
    scope: super::TipRequestScope,
    cancel: &Arc<AtomicBool>,
    recorded: Option<BlockHeight>,
) -> Option<Result<BlockHeight, String>> {
    let tip = tokio::select! {
        biased;
        _ = watch_for_cancel(cancel) => return None,
        r = super::get_latest_block_recorded(
            client,
            lightwalletd_url,
            network,
            scope,
            || cancel.load(Ordering::Relaxed),
        ) => r,
    };
    Some(
        tip.map_err(|e| format!("get_latest_block: {e}"))
            .and_then(|tip| match recorded {
                Some(height) if u64::from(u32::from(height)) == tip.height => Ok(height),
                _ => update_mempool_chain_tip(db_path, network, tip.height)
                    .map_err(|e| format!("update_chain_tip({}): {e}", tip.height)),
            }),
    )
}

/// The observer's reconnect ladder: 1s after the first consecutive
/// failure, 30s after each later one. Matches the SDK's
/// `LightWalletClientImpl.kt:313–327` reconnect ladder and applies
/// uniformly to channel-open, tip-refresh, stream-start, and
/// stream-read failures.
///
/// A transaction, clean EOF, or quiet start resets the failure count.
/// Accepting the stream alone leaves it intact so a server that
/// accepts each stream and immediately errors still backs off.
#[derive(Default)]
struct ReconnectBackoff {
    consecutive_errors: u32,
}

impl ReconnectBackoff {
    const INITIAL: Duration = Duration::from_secs(1);
    const LATER: Duration = Duration::from_secs(30);

    /// Counts one more consecutive failure and returns the delay
    /// before the next attempt.
    fn record_error(&mut self) -> Duration {
        self.consecutive_errors = self.consecutive_errors.saturating_add(1);
        if self.consecutive_errors <= 1 {
            Self::INITIAL
        } else {
            Self::LATER
        }
    }

    /// Resets the ladder after the stream delivered data.
    fn record_progress(&mut self) {
        self.consecutive_errors = 0;
    }

    /// Resets the ladder after the server's normal end-of-block
    /// close and returns the reconnect delay.
    fn record_clean_eof(&mut self) -> Duration {
        self.consecutive_errors = 0;
        Self::INITIAL
    }

    /// Resets the ladder after waiting for headers past the quiet bound.
    fn record_quiet(&mut self) -> Duration {
        self.consecutive_errors = 0;
        Self::INITIAL
    }
}

/// Returns when `cancel` flips to `true`. Used inside the
/// observer's `tokio::select!` so a cancel arriving while the
/// tonic stream is blocked inside `message().await` preempts
/// the read within at most 100ms instead of waiting for the
/// server's next block-boundary EOF.
async fn watch_for_cancel(cancel: &Arc<AtomicBool>) {
    loop {
        if cancel.load(Ordering::Relaxed) {
            return;
        }
        tokio::time::sleep(Duration::from_millis(100)).await;
    }
}

fn update_mempool_chain_tip(
    db_path: &str,
    network: WalletNetwork,
    height: u64,
) -> Result<BlockHeight, String> {
    let height_u32 =
        u32::try_from(height).map_err(|_| format!("chain tip height {height} exceeds u32"))?;
    crate::wallet::sync::update_chain_tip(db_path, network, u64::from(height_u32))?;
    Ok(BlockHeight::from_u32(height_u32))
}

fn store_mempool_tx(db_path: &str, network: WalletNetwork, tx: &Transaction) -> Result<(), String> {
    use crate::wallet::db::{open_mempool_wallet_db, with_wallet_db_write_lock};
    use zcash_client_backend::data_api::wallet::decrypt_and_store_transaction;
    use zcash_client_sqlite::error::SqliteClientError;

    with_wallet_db_write_lock("mempool.store", || {
        let mut db = open_mempool_wallet_db(db_path, network)?;
        decrypt_and_store_transaction(&network, &mut db, tx, None).map_err(|err| match &err {
            SqliteClientError::DbError(rusqlite::Error::SqliteFailure(code, _)) => {
                format!(
                    "Failed to decrypt/store transaction (SQLite {}): {err}",
                    code.extended_code
                )
            }
            _ => format!("Failed to decrypt/store transaction: {err}"),
        })
    })
}

/// Parse `raw_tx`, compute the txid, skip duplicate wallet-relevant
/// observations and very recent unmatched observations, and emit a
/// [`MempoolTxEvent`] only for wallet-relevant txs.
///
/// Unmatched transactions (other people's txs) are silently
/// dropped on the Rust side without crossing the FRB bridge.
/// Unknown txs may still pay the cost of shielded trial decryption,
/// but they never take the wallet DB write lock unless a shielded
/// output decrypts for one of our accounts' viewing keys. One-time swap keys
/// are never tried here. Transparent inbound transactions are still
/// discovered by the normal sync path.
///
/// All failures are logged and swallowed — one un-parseable tx
/// must not break the observer loop.
fn handle_mempool_tx<F>(
    db_path: &str,
    network: WalletNetwork,
    chain_tip_height: BlockHeight,
    seen_cache: &mut TxidSeenCache,
    unmatched_cache: &mut TxidTtlCache,
    stats: &mut MempoolObserverStats,
    raw_tx: &RawTransaction,
    emit: &F,
) where
    F: Fn(MempoolTxEvent),
{
    stats.record_tx(raw_tx.data.len());

    // Parse far enough to get the txid. `BranchId::Sapling` matches
    // what the sync loop's enhance path uses; any new-network-era
    // txs that fail parse here would also fail there and surface
    // via the regular scan instead.
    let tx = match zcash_client_backend::data_api::read_history_transaction(
        &raw_tx.data[..],
        BranchId::Sapling,
    ) {
        Ok(t) => t,
        Err(e) => {
            stats.record_parse_fail();
            log::debug!("mempool: Transaction::read failed: {e}");
            return;
        }
    };
    let txid = tx.txid();
    let txid_hex = format!("{txid}");
    let txid_bytes = txid.as_ref().to_vec();

    if seen_cache.contains(&txid_bytes) {
        stats.record_seen_skip();
        return;
    }

    let known = match lookup_known_pending_tx(db_path, &txid_bytes) {
        Ok(known) => known,
        Err(e) => {
            stats.record_pending_lookup_fail();
            log::debug!("mempool: DB lookup for {txid_hex} failed: {e}");
            return;
        }
    };

    if known.matched || !known.account_uuids.is_empty() {
        stats.record_known_pending_hit();
        let decrypt_started_at = Instant::now();
        let decrypted_account_uuids =
            match trial_decrypt_account_uuids(db_path, network, chain_tip_height, &tx) {
                Ok(accounts) => {
                    stats.record_trial_decrypt(decrypt_started_at.elapsed(), !accounts.is_empty());
                    accounts
                }
                Err(e) => {
                    stats.record_trial_decrypt_fail(decrypt_started_at.elapsed());
                    log::debug!("mempool: trial decrypt for known {txid_hex} failed: {e}");
                    Vec::new()
                }
            };
        let (account_uuids, has_new_account) =
            merge_account_uuids(&known.account_uuids, &decrypted_account_uuids);

        if has_new_account {
            let store_started_at = Instant::now();
            match store_mempool_tx(db_path, network, &tx) {
                Ok(()) => {
                    stats.record_store(store_started_at.elapsed(), true);
                    emit_wallet_relevant_tx(
                        txid_hex,
                        txid_bytes,
                        account_uuids,
                        seen_cache,
                        emit,
                        "stored known tx",
                    );
                    return;
                }
                Err(e) => {
                    stats.record_store(store_started_at.elapsed(), false);
                    log::warn!("mempool: failed to store known tx {txid_hex}: {e}");
                }
            }
        }

        // `matched=true` with no account UUIDs is possible while the
        // transaction table has an unmined row but the account-scoped view
        // has not projected it yet. Dart treats empty account scope as the
        // legacy "refresh active account" fallback.
        emit_wallet_relevant_tx(
            txid_hex,
            txid_bytes,
            known.account_uuids,
            seen_cache,
            emit,
            "matched tx",
        );
        return;
    }

    let now = Instant::now();
    if unmatched_cache.contains_unexpired(&txid_bytes, now) {
        stats.record_seen_skip();
        return;
    }

    let decrypt_started_at = Instant::now();
    let account_uuids = match trial_decrypt_account_uuids(db_path, network, chain_tip_height, &tx) {
        Ok(accounts) => {
            stats.record_trial_decrypt(decrypt_started_at.elapsed(), !accounts.is_empty());
            accounts
        }
        Err(e) => {
            stats.record_trial_decrypt_fail(decrypt_started_at.elapsed());
            log::debug!("mempool: trial decrypt for {txid_hex} failed: {e}");
            return;
        }
    };

    if account_uuids.is_empty() {
        unmatched_cache.insert(txid_bytes, Instant::now());
        return;
    }

    let store_started_at = Instant::now();
    match store_mempool_tx(db_path, network, &tx) {
        Ok(()) => {
            stats.record_store(store_started_at.elapsed(), true);
            emit_wallet_relevant_tx(
                txid_hex,
                txid_bytes,
                account_uuids,
                seen_cache,
                emit,
                "stored inbound tx",
            );
        }
        Err(e) => {
            stats.record_store(store_started_at.elapsed(), false);
            log::warn!("mempool: failed to store inbound tx {txid_hex}: {e}");
        }
    }
}

fn log_stats_if_due(stats: &mut MempoolObserverStats) {
    if let Some(line) = stats.take_summary_if_due(Instant::now()) {
        log::info!("{line}");
    }
}

fn emit_wallet_relevant_tx<F>(
    txid_hex: String,
    txid_bytes: Vec<u8>,
    account_uuids: Vec<String>,
    seen_cache: &mut TxidSeenCache,
    emit: &F,
    log_label: &str,
) where
    F: Fn(MempoolTxEvent),
{
    seen_cache.insert(txid_bytes);
    log::info!("mempool: {log_label} {txid_hex}");
    emit(MempoolTxEvent {
        txid_hex: txid_hex.clone(),
        account_uuids: account_uuids.clone(),
        matched: true,
    });
}

/// Read-only lookup: does the wallet know about this txid as an
/// unmined transaction, and which accounts currently map to it?
/// Uses one SQLite connection for both checks and never takes the
/// wallet write lock, so it is safe while the scan loop is writing.
fn lookup_known_pending_tx(db_path: &str, txid_bytes: &[u8]) -> Result<KnownPendingTx, String> {
    use rusqlite::OptionalExtension;

    let conn = crate::wallet::sync::open_readonly_conn_fail_fast(db_path)
        .map_err(|e| format!("open DB: {e}"))?;

    let matched = conn
        .query_row(
            "SELECT 1 FROM transactions WHERE txid = ?1 AND mined_height IS NULL LIMIT 1",
            [txid_bytes],
            |row| row.get::<_, i64>(0),
        )
        .optional()
        .map_err(|e| format!("transactions query: {e}"))?
        .is_some();

    // `v_transactions` is derived from `transactions`, so a missing base row cannot have an
    // account mapping. Avoid materializing the wallet-wide history view for unrelated mempool txs.
    if !matched {
        return Ok(KnownPendingTx {
            matched: false,
            account_uuids: Vec::new(),
        });
    }

    let mut stmt = conn
        .prepare(
            "SELECT DISTINCT account_uuid \
             FROM v_transactions \
             WHERE txid = ?1 AND mined_height IS NULL",
        )
        .map_err(|e| format!("account prepare: {e}"))?;

    let rows = stmt
        .query_map([txid_bytes], |row| {
            let bytes: Vec<u8> = row.get(0)?;
            let uuid = uuid::Uuid::from_slice(&bytes).map_err(|e| {
                rusqlite::Error::FromSqlConversionFailure(
                    bytes.len(),
                    rusqlite::types::Type::Blob,
                    Box::new(e),
                )
            })?;
            Ok(uuid.to_string())
        })
        .map_err(|e| format!("account query: {e}"))?;

    let mut account_uuids = rows
        .collect::<Result<Vec<_>, _>>()
        .map_err(|e| format!("account row: {e}"))?;
    account_uuids.sort();

    Ok(KnownPendingTx {
        matched,
        account_uuids,
    })
}

fn trial_decrypt_account_uuids(
    db_path: &str,
    network: WalletNetwork,
    chain_tip_height: BlockHeight,
    tx: &Transaction,
) -> Result<Vec<String>, String> {
    let db = crate::wallet::sync::open_wallet_db_for_read(db_path, network)
        .map_err(|e| format!("open wallet DB: {e}"))?;
    let ufvks = db
        .get_unified_full_viewing_keys()
        .map_err(|e| format!("get UFVKs: {e}"))?;
    let switched = db
        .get_switched_ironwood_keys()
        .map_err(|e| format!("get switched keys: {e}"))?;
    let decrypted = zcash_client_backend::decrypt_transaction_with_switched_keys(
        &network,
        None,
        Some(chain_tip_height),
        tx,
        &ufvks,
        &switched,
    );

    let mut accounts = BTreeSet::new();
    for output in decrypted.sapling_outputs() {
        accounts.insert(output.account().expose_uuid().to_string());
    }
    for output in decrypted.orchard_outputs() {
        accounts.insert(output.account().expose_uuid().to_string());
    }
    for output in decrypted.ironwood_outputs() {
        accounts.insert(output.account().expose_uuid().to_string());
    }

    Ok(accounts.into_iter().collect())
}

fn merge_account_uuids(known: &[String], decrypted: &[String]) -> (Vec<String>, bool) {
    let known_set = known.iter().cloned().collect::<BTreeSet<_>>();
    let mut merged = known_set.clone();
    let mut has_new_account = false;

    for account_uuid in decrypted {
        if !known_set.contains(account_uuid) {
            has_new_account = true;
        }
        merged.insert(account_uuid.clone());
    }

    (merged.into_iter().collect(), has_new_account)
}

/// Cancel-aware sleep. Breaks into 100ms slices so a pending
/// cancel is noticed within that window instead of waiting for
/// the full duration.
async fn sleep_respecting_cancel(duration: Duration, cancel: &Arc<AtomicBool>) {
    let start = Instant::now();
    while start.elapsed() < duration {
        if cancel.load(Ordering::Relaxed) {
            return;
        }
        tokio::time::sleep(Duration::from_millis(100)).await;
    }
}

#[cfg(test)]
mod tests {
    //! Unit tests for the mempool observer's DB-facing helpers and
    //! its cancel-aware sleep.
    //!
    //! `run_mempool_observer` itself runs here only against a scripted
    //! lightwalletd, for its tip reads around a subscription. What
    //! we test in isolation is:
    //!
    //!   * `lookup_known_pending_tx`, the read-only lookup that
    //!     decides whether each parsed mempool tx is already known
    //!     and which account UUIDs it maps to. Its SQL has to stay
    //!     in sync with the `transactions` / `v_transactions` table
    //!     shapes and the "unmined" definition (`mined_height IS NULL`).
    //!
    //!   * The txid caches that bound duplicate work without making
    //!     unmatched txs permanent false negatives.
    //!
    //!   * `sleep_respecting_cancel`, which must (a) return early
    //!     when `cancel` flips and (b) at minimum sleep through the
    //!     requested duration when `cancel` stays false. Both
    //!     properties are load-bearing for the reconnect loop's
    //!     responsiveness.
    use super::*;
    use tempfile::NamedTempFile;

    /// Create a throwaway SQLite database with a stand-in
    /// `transactions` table. `zcash_client_sqlite` stores far more
    /// columns here than we query, so we only materialize the ones
    /// `lookup_known_pending_tx` actually reads.
    fn fresh_db() -> NamedTempFile {
        let file = NamedTempFile::new().unwrap();
        let conn = rusqlite::Connection::open(file.path()).unwrap();
        conn.execute_batch(
            "CREATE TABLE transactions (
                 txid BLOB NOT NULL,
                 mined_height INTEGER
             );
             CREATE TABLE v_transactions (
                 account_uuid BLOB NOT NULL,
                 txid BLOB NOT NULL,
                 mined_height INTEGER,
                 block_time INTEGER
             );",
        )
        .unwrap();
        file
    }

    fn insert_tx(db: &NamedTempFile, txid: &[u8], mined_height: Option<i64>) {
        let conn = rusqlite::Connection::open(db.path()).unwrap();
        conn.execute(
            "INSERT INTO transactions (txid, mined_height) VALUES (?1, ?2)",
            rusqlite::params![txid, mined_height],
        )
        .unwrap();
    }

    fn insert_v_transaction(
        db: &NamedTempFile,
        txid: &[u8],
        account_uuid: uuid::Uuid,
        mined_height: Option<i64>,
    ) {
        let conn = rusqlite::Connection::open(db.path()).unwrap();
        conn.execute(
            "INSERT INTO v_transactions (account_uuid, txid, mined_height)
             VALUES (?1, ?2, ?3)",
            rusqlite::params![account_uuid.as_bytes().as_slice(), txid, mined_height],
        )
        .unwrap();
    }

    #[test]
    fn reconnect_backoff_climbs_on_consecutive_errors() {
        let mut backoff = ReconnectBackoff::default();
        assert_eq!(backoff.record_error(), ReconnectBackoff::INITIAL);
        assert_eq!(backoff.record_error(), ReconnectBackoff::LATER);
        assert_eq!(backoff.record_error(), ReconnectBackoff::LATER);
    }

    #[test]
    fn reconnect_backoff_accept_then_fail_streams_keep_climbing() {
        // An accepted stream that errors before delivering any tx
        // records no progress, so the second such failure already
        // waits the later delay.
        let mut backoff = ReconnectBackoff::default();
        assert_eq!(backoff.record_error(), ReconnectBackoff::INITIAL);
        assert_eq!(backoff.record_error(), ReconnectBackoff::LATER);
    }

    #[test]
    fn reconnect_backoff_resets_after_stream_progress() {
        let mut backoff = ReconnectBackoff::default();
        backoff.record_error();
        backoff.record_error();
        backoff.record_progress();
        assert_eq!(backoff.record_error(), ReconnectBackoff::INITIAL);
    }

    #[test]
    fn reconnect_backoff_resets_after_clean_eof() {
        let mut backoff = ReconnectBackoff::default();
        backoff.record_error();
        backoff.record_error();
        assert_eq!(backoff.record_clean_eof(), ReconnectBackoff::INITIAL);
        assert_eq!(backoff.record_error(), ReconnectBackoff::INITIAL);
    }

    #[test]
    fn a_quiet_stream_resets_the_reconnect_ladder() {
        let mut backoff = ReconnectBackoff::default();
        backoff.record_error();
        backoff.record_error();
        assert_eq!(backoff.record_quiet(), ReconnectBackoff::INITIAL);
        assert_eq!(backoff.record_error(), ReconnectBackoff::INITIAL);
        assert_eq!(backoff.record_error(), ReconnectBackoff::LATER);
    }

    #[test]
    fn the_quiet_bound_is_three_block_spacings() {
        use zcash_protocol::consensus::{NetworkUpgrade, Parameters};
        let network = WalletNetwork::Main;
        let nu7 = network.activation_height(NetworkUpgrade::Nu7).unwrap();
        assert_eq!(
            quiet_stream_bound(network, nu7 - 1),
            Duration::from_secs(225)
        );
        assert_eq!(quiet_stream_bound(network, nu7), Duration::from_secs(75));
    }

    #[test]
    fn observed_tip_reports_only_a_read_above_the_previous_one() {
        let mut tip = ObservedTip::default();
        let h = BlockHeight::from_u32;
        assert!(!tip.advanced(h(100)));
        assert!(!tip.advanced(h(100)));
        assert!(tip.advanced(h(101)));
        assert!(!tip.advanced(h(99)));
        assert!(tip.advanced(h(100)));
    }

    #[tokio::test]
    async fn tip_recheck_writes_the_wallet_only_for_a_new_height() {
        let _route = crate::network_privacy::test_route_policy::lock_route_policy();
        let lwd = super::super::test_lwd::CapturingLwd::start_with(Vec::new(), 100, |_| {}).await;
        // No wallet can be opened here, so only a skipped write succeeds.
        let path = "/nonexistent-vizor-test-dir/wallet.db";
        let cancel = Arc::new(AtomicBool::new(false));
        let read = |recorded| {
            let mut client = lwd.client.clone();
            let url = lwd.url.clone();
            let cancel = cancel.clone();
            async move {
                refresh_observer_tip(
                    &mut client,
                    path,
                    WalletNetwork::Regtest,
                    &url,
                    super::super::TipRequestScope::capture(),
                    &cancel,
                    recorded,
                )
                .await
                .unwrap()
            }
        };
        let h = BlockHeight::from_u32;
        assert_eq!(read(Some(h(100))).await, Ok(h(100)));
        assert!(read(Some(h(99)))
            .await
            .unwrap_err()
            .contains("update_chain_tip"));
        assert!(read(None).await.unwrap_err().contains("update_chain_tip"));
    }

    /// A lightwalletd that sends the stream's response only once released:
    /// before that, each `GetMempoolStream` stays pending with no headers,
    /// as lightwalletd v0.6.1 and v0.6.3 can do. Released streams
    /// end at once, as at a new block.
    async fn lwd_withholding_stream_response(
        released: Arc<AtomicBool>,
        streams: Arc<std::sync::atomic::AtomicUsize>,
    ) -> (String, tokio::task::JoinHandle<()>) {
        use bytes::Bytes;
        use http_body_util::Full;
        use std::convert::Infallible;
        use zcash_client_backend::proto::service::BlockId;

        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let url = format!("http://{}", listener.local_addr().unwrap());
        let server = tokio::spawn(async move {
            loop {
                let (stream, _) = listener.accept().await.unwrap();
                let released = released.clone();
                let streams = streams.clone();
                tokio::spawn(async move {
                    let service = hyper::service::service_fn(
                        move |request: hyper::Request<hyper::body::Incoming>| {
                            let released = released.clone();
                            let streams = streams.clone();
                            async move {
                                let grpc = hyper::Response::builder()
                                    .header("content-type", "application/grpc")
                                    .header("grpc-status", "0");
                                let body = if request.uri().path().ends_with("/GetLatestBlock") {
                                    super::super::test_lwd::grpc_frame(&BlockId {
                                        height: 100,
                                        hash: vec![0; 32],
                                    })
                                } else {
                                    streams.fetch_add(1, Ordering::SeqCst);
                                    if !released.load(Ordering::SeqCst) {
                                        std::future::pending::<()>().await;
                                    }
                                    Bytes::new()
                                };
                                Ok::<_, Infallible>(grpc.body(Full::new(body)).unwrap())
                            }
                        },
                    );
                    let _ = hyper::server::conn::http2::Builder::new(
                        hyper_util::rt::TokioExecutor::new(),
                    )
                    .serve_connection(hyper_util::rt::TokioIo::new(stream), service)
                    .await;
                });
            }
        });
        (url, server)
    }

    /// A start that gets no response can be a healthy empty mempool.
    /// The observer retries after 1 s and reports EOF once a stream answers.
    #[tokio::test]
    async fn a_silent_stream_start_reconnects_without_backing_off() {
        let _route = crate::network_privacy::test_route_policy::lock_route_policy();
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("wallet.db").to_str().unwrap().to_owned();
        crate::wallet::keys::ensure_db_initialized(&path, WalletNetwork::Regtest).unwrap();
        let released = Arc::new(AtomicBool::new(false));
        let streams = Arc::new(std::sync::atomic::AtomicUsize::new(0));
        let (url, server) =
            lwd_withholding_stream_response(released.clone(), streams.clone()).await;
        let cancel = Arc::new(AtomicBool::new(false));
        let events = Arc::new(std::sync::Mutex::new(Vec::new()));
        let recorded = events.clone();
        let observer = tokio::spawn(observe_mempool(
            path,
            WalletNetwork::Regtest,
            url,
            cancel.clone(),
            |_| {},
            move |event| {
                recorded.lock().unwrap().push(match event {
                    MempoolBlockEvent::StreamEnded => None,
                    MempoolBlockEvent::TipAdvanced(height) => Some(height),
                });
            },
            |_| Duration::from_millis(200),
        ));

        // An error would wait 1 s, then 30 s; quiet starts keep the 1 s step.
        let deadline = Instant::now() + Duration::from_secs(30);
        while streams.load(Ordering::SeqCst) < 3 && Instant::now() < deadline {
            tokio::time::sleep(Duration::from_millis(20)).await;
        }
        assert!(streams.load(Ordering::SeqCst) >= 3);
        assert!(events.lock().unwrap().is_empty());

        released.store(true, Ordering::SeqCst);
        while events.lock().unwrap().is_empty() && Instant::now() < deadline {
            tokio::time::sleep(Duration::from_millis(20)).await;
        }
        cancel.store(true, Ordering::Relaxed);
        observer.await.unwrap().unwrap();
        server.abort();
        assert_eq!(events.lock().unwrap().first(), Some(&None));
    }

    /// A scripted lightwalletd: `GetLatestBlock` answers `tip`, and each
    /// `GetMempoolStream` raises `tip` to `block_on_subscribe` while it
    /// registers, then stays open with no transactions and no EOF.
    async fn lwd_with_block_on_subscribe(
        tip: Arc<std::sync::atomic::AtomicU64>,
        block_on_subscribe: u64,
    ) -> (String, tokio::task::JoinHandle<()>) {
        use bytes::Bytes;
        use http_body_util::{BodyExt, Full, StreamBody};
        use std::convert::Infallible;
        use zcash_client_backend::proto::service::BlockId;

        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let url = format!("http://{}", listener.local_addr().unwrap());
        let server = tokio::spawn(async move {
            loop {
                let (stream, _) = listener.accept().await.unwrap();
                let tip = tip.clone();
                tokio::spawn(async move {
                    let service = hyper::service::service_fn(
                        move |request: hyper::Request<hyper::body::Incoming>| {
                            let tip = tip.clone();
                            async move {
                                let grpc = hyper::Response::builder()
                                    .header("content-type", "application/grpc");
                                let response = if request.uri().path().ends_with("/GetLatestBlock")
                                {
                                    let block = BlockId {
                                        height: tip.load(Ordering::SeqCst),
                                        hash: vec![0; 32],
                                    };
                                    grpc.header("grpc-status", "0").body(
                                        Full::new(super::super::test_lwd::grpc_frame(&block))
                                            .boxed(),
                                    )
                                } else {
                                    tip.fetch_max(block_on_subscribe, Ordering::SeqCst);
                                    grpc.body(
                                        StreamBody::new(futures::stream::pending::<
                                            Result<hyper::body::Frame<Bytes>, Infallible>,
                                        >(
                                        ))
                                        .boxed(),
                                    )
                                };
                                Ok::<_, Infallible>(response.unwrap())
                            }
                        },
                    );
                    let _ = hyper::server::conn::http2::Builder::new(
                        hyper_util::rt::TokioExecutor::new(),
                    )
                    .serve_connection(hyper_util::rt::TokioIo::new(stream), service)
                    .await;
                });
            }
        });
        (url, server)
    }

    /// lightwalletd keeps a new stream open through a block that another
    /// subscriber's refresh noticed before this stream registered. The tip
    /// read after the stream is accepted reports it without waiting for
    /// the next block.
    #[tokio::test]
    async fn observer_reports_a_block_that_lands_while_its_stream_registers() {
        let _route = crate::network_privacy::test_route_policy::lock_route_policy();
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("wallet.db").to_str().unwrap().to_owned();
        crate::wallet::keys::ensure_db_initialized(&path, WalletNetwork::Regtest).unwrap();
        let tip = Arc::new(std::sync::atomic::AtomicU64::new(100));
        let (url, server) = lwd_with_block_on_subscribe(tip, 101).await;
        let cancel = Arc::new(AtomicBool::new(false));
        let events = Arc::new(std::sync::Mutex::new(Vec::new()));
        let recorded = events.clone();
        let observer = tokio::spawn(run_mempool_observer(
            path,
            WalletNetwork::Regtest,
            url,
            cancel.clone(),
            |_| {},
            move |event| {
                recorded.lock().unwrap().push(match event {
                    MempoolBlockEvent::StreamEnded => None,
                    MempoolBlockEvent::TipAdvanced(height) => Some(height),
                });
            },
        ));

        let deadline = Instant::now() + Duration::from_secs(30);
        while events.lock().unwrap().is_empty() && Instant::now() < deadline {
            tokio::time::sleep(Duration::from_millis(20)).await;
        }
        cancel.store(true, Ordering::Relaxed);
        observer.await.unwrap().unwrap();
        server.abort();
        assert_eq!(*events.lock().unwrap(), [Some(101)]);
    }

    #[test]
    fn lookup_known_pending_tx_finds_unmined_tx() {
        let db = fresh_db();
        let txid = [0x01u8; 32];
        insert_tx(&db, &txid, None);
        let found = lookup_known_pending_tx(db.path().to_str().unwrap(), &txid).unwrap();
        assert!(
            found.matched,
            "unmined tx in DB must register as known pending"
        );
    }

    #[test]
    fn lookup_known_pending_tx_ignores_mined_tx() {
        // The whole point of the "unmined" filter: if sync already
        // settled this tx into a block, we don't care that it's
        // bouncing around the mempool (shouldn't be anyway, but
        // lightwalletd can briefly relay stale mined txs).
        let db = fresh_db();
        let txid = [0x02u8; 32];
        insert_tx(&db, &txid, Some(2_500_000));
        let found = lookup_known_pending_tx(db.path().to_str().unwrap(), &txid).unwrap();
        assert!(!found.matched, "mined tx must NOT count as known pending");
    }

    #[test]
    fn lookup_known_pending_tx_handles_unknown_tx() {
        let db = fresh_db();
        let known_txid = [0x03u8; 32];
        let unknown_txid = [0x04u8; 32];
        insert_tx(&db, &known_txid, None);
        let found = lookup_known_pending_tx(db.path().to_str().unwrap(), &unknown_txid).unwrap();
        assert!(!found.matched, "txid not in DB must return false");
    }

    #[test]
    fn lookup_known_pending_tx_handles_empty_db() {
        // Baseline: cold wallet with no txs at all still returns Ok(false),
        // not an error. The observer's fall-through branch relies on
        // this — a missing-row condition is "not matched", not a bug.
        let db = fresh_db();
        let txid = [0x05u8; 32];
        let found = lookup_known_pending_tx(db.path().to_str().unwrap(), &txid).unwrap();
        assert!(!found.matched);
    }

    #[test]
    fn seen_cache_evicts_oldest_txid() {
        let mut cache = TxidSeenCache::new(2);
        let first = vec![0x01; 32];
        let second = vec![0x02; 32];
        let third = vec![0x03; 32];

        cache.insert(first.clone());
        cache.insert(second.clone());
        assert!(cache.contains(&first));
        assert!(cache.contains(&second));

        cache.insert(third.clone());
        assert!(!cache.contains(&first));
        assert!(cache.contains(&second));
        assert!(cache.contains(&third));
    }

    #[test]
    fn ttl_cache_skips_only_until_expiry() {
        let mut cache = TxidTtlCache::new(2, Duration::from_secs(10));
        let now = Instant::now();
        let txid = vec![0x0a; 32];

        assert!(!cache.contains_unexpired(&txid, now));
        cache.insert(txid.clone(), now);
        assert!(cache.contains_unexpired(&txid, now + Duration::from_secs(9)));
        assert!(!cache.contains_unexpired(&txid, now + Duration::from_secs(10)));
        assert!(!cache.contains_unexpired(&txid, now + Duration::from_secs(11)));
    }

    #[test]
    fn ttl_cache_evicts_oldest_txid() {
        let mut cache = TxidTtlCache::new(2, Duration::from_secs(10));
        let now = Instant::now();
        let first = vec![0x01; 32];
        let second = vec![0x02; 32];
        let third = vec![0x03; 32];

        cache.insert(first.clone(), now);
        cache.insert(second.clone(), now);
        assert!(cache.contains_unexpired(&first, now));
        assert!(cache.contains_unexpired(&second, now));

        cache.insert(third.clone(), now);
        assert!(!cache.contains_unexpired(&first, now));
        assert!(cache.contains_unexpired(&second, now));
        assert!(cache.contains_unexpired(&third, now));
    }

    #[test]
    fn lookup_known_pending_tx_returns_distinct_accounts() {
        let db = fresh_db();
        let txid = [0x06u8; 32];
        let first_uuid = uuid::Uuid::parse_str("550e8400-e29b-41d4-a716-446655440000").unwrap();
        let second_uuid = uuid::Uuid::parse_str("67e55044-10b1-426f-9247-bb680e5fe0c8").unwrap();
        insert_tx(&db, &txid, None);
        insert_v_transaction(&db, &txid, first_uuid, None);
        insert_v_transaction(&db, &txid, first_uuid, None);
        insert_v_transaction(&db, &txid, second_uuid, None);
        insert_v_transaction(
            &db,
            &[0x07u8; 32],
            uuid::Uuid::parse_str("2c2f2a4b-9c64-41f8-9801-fd06553fd4f6").unwrap(),
            None,
        );

        let known = lookup_known_pending_tx(db.path().to_str().unwrap(), &txid).unwrap();
        assert_eq!(
            known.account_uuids,
            vec![first_uuid.to_string(), second_uuid.to_string()]
        );
    }

    #[test]
    fn lookup_unknown_tx_skips_transaction_history_view() {
        let db = fresh_db();
        let txid = [0x0au8; 32];
        let conn = rusqlite::Connection::open(db.path()).unwrap();
        conn.execute("DROP TABLE v_transactions", []).unwrap();

        let known = lookup_known_pending_tx(db.path().to_str().unwrap(), &txid).unwrap();

        assert!(!known.matched);
        assert!(known.account_uuids.is_empty());
    }

    #[test]
    fn lookup_known_pending_tx_ignores_mined_account_rows() {
        let db = fresh_db();
        let txid = [0x08u8; 32];
        let uuid = uuid::Uuid::parse_str("550e8400-e29b-41d4-a716-446655440000").unwrap();
        insert_tx(&db, &txid, None);
        insert_v_transaction(&db, &txid, uuid, Some(2_500_000));

        let known = lookup_known_pending_tx(db.path().to_str().unwrap(), &txid).unwrap();
        assert!(known.account_uuids.is_empty());
    }

    #[test]
    fn lookup_known_pending_tx_returns_match_and_accounts() {
        let db = fresh_db();
        let txid = [0x09u8; 32];
        let first_uuid = uuid::Uuid::parse_str("550e8400-e29b-41d4-a716-446655440000").unwrap();
        let second_uuid = uuid::Uuid::parse_str("67e55044-10b1-426f-9247-bb680e5fe0c8").unwrap();
        insert_tx(&db, &txid, None);
        insert_v_transaction(&db, &txid, second_uuid, None);
        insert_v_transaction(&db, &txid, first_uuid, None);
        insert_v_transaction(&db, &txid, first_uuid, None);

        let known = lookup_known_pending_tx(db.path().to_str().unwrap(), &txid).unwrap();

        assert!(known.matched);
        assert_eq!(
            known.account_uuids,
            vec![first_uuid.to_string(), second_uuid.to_string()]
        );
    }

    #[test]
    fn merge_account_uuids_detects_new_decrypted_accounts() {
        let known = vec![
            "67e55044-10b1-426f-9247-bb680e5fe0c8".to_string(),
            "550e8400-e29b-41d4-a716-446655440000".to_string(),
        ];
        let decrypted = vec![
            "550e8400-e29b-41d4-a716-446655440000".to_string(),
            "2c2f2a4b-9c64-41f8-9801-fd06553fd4f6".to_string(),
        ];

        let (merged, has_new_account) = merge_account_uuids(&known, &decrypted);

        assert!(has_new_account);
        assert_eq!(
            merged,
            vec![
                "2c2f2a4b-9c64-41f8-9801-fd06553fd4f6".to_string(),
                "550e8400-e29b-41d4-a716-446655440000".to_string(),
                "67e55044-10b1-426f-9247-bb680e5fe0c8".to_string(),
            ]
        );
    }

    #[test]
    fn merge_account_uuids_avoids_store_when_decrypted_accounts_are_known() {
        let known = vec![
            "550e8400-e29b-41d4-a716-446655440000".to_string(),
            "67e55044-10b1-426f-9247-bb680e5fe0c8".to_string(),
        ];
        let decrypted = vec![
            "67e55044-10b1-426f-9247-bb680e5fe0c8".to_string(),
            "550e8400-e29b-41d4-a716-446655440000".to_string(),
        ];

        let (merged, has_new_account) = merge_account_uuids(&known, &decrypted);

        assert!(!has_new_account);
        assert_eq!(
            merged,
            vec![
                "550e8400-e29b-41d4-a716-446655440000".to_string(),
                "67e55044-10b1-426f-9247-bb680e5fe0c8".to_string(),
            ]
        );
    }

    #[test]
    fn stats_summary_reports_volume_and_latency() {
        let start = Instant::now();
        let mut stats = MempoolObserverStats::new(start);
        stats.record_tx(100);
        stats.record_tx(50);
        stats.record_seen_skip();
        stats.record_known_pending_hit();
        stats.record_trial_decrypt(Duration::from_millis(10), false);
        stats.record_trial_decrypt(Duration::from_millis(30), true);
        stats.record_store(Duration::from_millis(40), true);
        stats.record_store(Duration::from_millis(80), false);
        stats.record_stream_quiet();

        let line = stats.summary_line(Duration::from_secs(30)).unwrap();
        assert!(line.contains("tx=2"));
        assert!(line.contains("bytes=150"));
        assert!(line.contains("seen_skip=1"));
        assert!(line.contains("known_hit=1"));
        assert!(line.contains("decrypt=2"));
        assert!(line.contains("decrypt_hit=1"));
        assert!(line.contains("decrypt_avg=20.0ms"));
        assert!(line.contains("decrypt_max=30.0ms"));
        assert!(line.contains("store_ok=1"));
        assert!(line.contains("store_fail=1"));
        assert!(line.contains("store_avg=60.0ms"));
        assert!(line.contains("store_max=80.0ms"));
        assert!(line.contains("stream_quiet=1"));
    }

    #[test]
    fn stats_take_summary_resets_after_interval() {
        let start = Instant::now();
        let mut stats = MempoolObserverStats::new(start);
        stats.record_tx(10);

        assert!(stats
            .take_summary_if_due(start + Duration::from_secs(29))
            .is_none());
        assert!(stats
            .take_summary_if_due(start + Duration::from_secs(30))
            .is_some());
        assert!(
            stats
                .take_summary_if_due(start + Duration::from_secs(60))
                .is_none(),
            "no activity after reset should not log empty windows"
        );
    }

    #[tokio::test]
    async fn sleep_respecting_cancel_returns_early_on_cancel() {
        // Flip the cancel flag and the sleep must return well before
        // the nominal duration elapses. We use a 2s nominal duration
        // and a 300ms hard ceiling to leave slack for CI jitter while
        // still catching the "ignores cancel" regression (that would
        // wait the full 2s).
        let cancel = Arc::new(AtomicBool::new(false));
        let cancel_clone = cancel.clone();
        tokio::spawn(async move {
            tokio::time::sleep(Duration::from_millis(50)).await;
            cancel_clone.store(true, Ordering::Relaxed);
        });
        let start = Instant::now();
        sleep_respecting_cancel(Duration::from_secs(2), &cancel).await;
        let elapsed = start.elapsed();
        assert!(
            elapsed < Duration::from_millis(500),
            "sleep must return early after cancel: elapsed={elapsed:?}"
        );
    }

    #[tokio::test]
    async fn watch_for_cancel_returns_when_flag_flips() {
        // `watch_for_cancel` is used inside the observer's
        // `tokio::select!` to preempt a stream read that's stuck
        // waiting on lightwalletd. If it didn't return promptly
        // after `cancel` flipped, the select arm would never
        // win and `stop_mempool_observer` would silently wait
        // for the next block-boundary EOF (~75s on mainnet).
        let cancel = Arc::new(AtomicBool::new(false));
        let cancel_clone = cancel.clone();
        tokio::spawn(async move {
            tokio::time::sleep(Duration::from_millis(50)).await;
            cancel_clone.store(true, Ordering::Relaxed);
        });
        let start = Instant::now();
        watch_for_cancel(&cancel).await;
        let elapsed = start.elapsed();
        assert!(
            elapsed < Duration::from_millis(500),
            "watch_for_cancel must return promptly after cancel: {elapsed:?}"
        );
    }

    #[tokio::test]
    async fn sleep_respecting_cancel_waits_when_not_cancelled() {
        // Complement of the above: when cancel stays false the
        // helper must actually wait out the requested duration
        // (otherwise the reconnect backoff ladder degenerates into
        // a tight loop).
        let cancel = Arc::new(AtomicBool::new(false));
        let start = Instant::now();
        sleep_respecting_cancel(Duration::from_millis(250), &cancel).await;
        let elapsed = start.elapsed();
        assert!(
            elapsed >= Duration::from_millis(200),
            "sleep must wait at least ~duration: elapsed={elapsed:?}"
        );
    }

    /// A v6 transaction paying `value` to `recipient` in Ironwood from a transparent
    /// coin the wallet does not know, as NEAR pays out. Its scripts, proof and
    /// signatures are placeholders, which parsing and trial decryption ignore.
    fn ironwood_payment(recipient: orchard::Address, value: u64) -> RawTransaction {
        use orchard::{
            builder::{Builder, BundleType},
            bundle::BundleVersion,
            primitives::redpallas::Signature,
        };
        use transparent::{
            address::Script,
            bundle::{Authorized as TransparentAuthorized, Bundle, OutPoint, TxIn},
        };
        use zcash_primitives::transaction::{Authorized, TransactionData};

        let funding = Bundle {
            vin: vec![TxIn::from_parts(
                OutPoint::new([9; 32], 0),
                Script::default(),
                u32::MAX,
            )],
            vout: vec![],
            authorization: TransparentAuthorized,
        };
        let version = BundleVersion::ironwood_v3();
        let mut builder = Builder::new(
            BundleType::DEFAULT,
            version,
            version.default_flags(),
            orchard::Anchor::empty_tree(),
        )
        .unwrap();
        builder
            .add_output(
                None,
                recipient,
                orchard::value::NoteValue::from_raw(value),
                [0; 512],
            )
            .unwrap();
        let (bundle, _) = builder
            .build::<zcash_protocol::value::ZatBalance>(voting_crypto_deps::rand::rngs::OsRng)
            .unwrap()
            .unwrap();
        let proof_size = orchard::Proof::expected_proof_size(bundle.actions().len());
        let bundle = bundle.map_authorization(
            &mut (),
            |_, _, _| Signature::from([0; 64]),
            |_, _| {
                orchard::bundle::Authorized::from_parts(
                    orchard::Proof::new(vec![0; proof_size]),
                    Signature::from([0; 64]),
                )
            },
        );
        let tx = TransactionData::<Authorized>::from_parts_v6(
            BranchId::Nu6_3,
            0,
            BlockHeight::from_u32(140),
            Some(funding),
            None,
            None,
            Some(bundle),
        )
        .unwrap()
        .freeze()
        .unwrap();
        let mut data = Vec::new();
        tx.write(&mut data).unwrap();
        RawTransaction { data, height: 0 }
    }

    #[test]
    fn inbound_store_survives_a_competing_balance_snapshot() {
        use crate::wallet::{balance_cache, db::open_mempool_wallet_db};
        use secrecy::SecretVec;
        use zcash_client_backend::data_api::{
            wallet::decrypt_and_store_transaction, Account as _, WalletWrite,
        };
        use zcash_client_sqlite::error::SqliteClientError;

        crate::wallet::network::configure_regtest_nu6_3_activation_height(100).unwrap();
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("wallet.db");
        let path = path.to_str().unwrap();
        let network = WalletNetwork::Regtest;
        let (account, _) = crate::wallet::keys::init_db_and_create_account(
            path,
            network,
            &SecretVec::new(vec![0; 32]),
            Some(100),
            "receiver",
        )
        .unwrap();
        let mut db = open_mempool_wallet_db(path, network).unwrap();
        let tip = BlockHeight::from_u32(110);
        db.update_chain_tip(tip).unwrap();
        let id = crate::wallet::keys::parse_account_uuid(&account).unwrap();
        let recipient = db
            .get_account(id)
            .unwrap()
            .unwrap()
            .ufvk()
            .unwrap()
            .orchard()
            .unwrap()
            .address_at(0u32, orchard::keys::Scope::External);
        let raw = ironwood_payment(recipient, 100_000);
        let payment = zcash_client_backend::data_api::read_history_transaction(
            &raw.data[..],
            BranchId::Sapling,
        )
        .unwrap();

        // Reproduce the store's read-before-write order. A separate connection
        // tries to commit a display snapshot after the wallet has read the tip.
        let snapshot_saved = db
            .transactionally(|writer| -> Result<bool, SqliteClientError> {
                assert_eq!(writer.chain_height()?, Some(tip));
                let saved = balance_cache::save(path, "regtest", &account, "during").is_ok();
                decrypt_and_store_transaction(&network, writer, &payment, None)?;
                Ok(saved)
            })
            .unwrap();
        assert!(!snapshot_saved);

        let stored = lookup_known_pending_tx(path, payment.txid().as_ref()).unwrap();
        assert!(stored.matched);
        assert_eq!(stored.account_uuids, vec![account.clone()]);
        balance_cache::save(path, "regtest", &account, "after").unwrap();
        assert_eq!(
            balance_cache::load(path, "regtest", &account)
                .unwrap()
                .as_deref(),
            Some("after")
        );
    }

    /// Mempool observation never discovers derived receiver payments, even for a registered key.
    #[test]
    fn receiver_payouts_wait_for_confirmed_pir_recovery() {
        use crate::wallet::db::{open_wallet_db_with_timeout, WALLET_DB_BUSY_TIMEOUT};
        use secrecy::SecretVec;
        use std::cell::RefCell;
        use zakura_one_time_ivk::{KeyId, Purpose};
        use zcash_client_backend::data_api::{Account as _, WalletRead as _, WalletWrite};

        crate::wallet::network::configure_regtest_nu6_3_activation_height(100).unwrap();
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("wallet.db");
        let path = path.to_str().unwrap();
        let network = WalletNetwork::Regtest;
        let (account, _) = crate::wallet::keys::init_db_and_create_account(
            path,
            network,
            &SecretVec::new(vec![0; 32]),
            Some(100),
            "swap",
        )
        .unwrap();
        let tip = BlockHeight::from_u32(110);
        let mut db = open_wallet_db_with_timeout(path, network, WALLET_DB_BUSY_TIMEOUT).unwrap();
        db.update_chain_tip(tip).unwrap();
        let conn = rusqlite::Connection::open(path).unwrap();
        conn.execute_batch(
            "INSERT INTO blocks(height,hash,time,sapling_tree) VALUES(110,zeroblob(32),0,X'000000');
             DELETE FROM scan_queue;
             INSERT INTO scan_queue(block_range_start,block_range_end,priority) VALUES(100,111,10);",
        )
        .unwrap();
        let account_id = crate::wallet::keys::parse_account_uuid(&account).unwrap();
        db.enable_one_time_recovery(account_id).unwrap();
        // Registers the receive window. Issuing I0 waits for its own history check.
        assert!(db
            .prepare_receive_reservation(
                account_id,
                crate::wallet::one_time_ivk::now().unwrap(),
                tip,
            )
            .unwrap()
            .is_err());
        let fvk = db
            .get_account(account_id)
            .unwrap()
            .unwrap()
            .ufvk()
            .unwrap()
            .orchard()
            .unwrap()
            .clone();
        drop(db);
        let receiver = |index: u64| -> orchard::Address {
            KeyId::new(Purpose::Receive, index)
                .derive(&fvk)
                .unwrap()
                .address_at(0u32, orchard::keys::Scope::External)
        };

        let events = RefCell::new(Vec::new());
        let mut seen = TxidSeenCache::new(8);
        let mut unmatched = TxidTtlCache::new(8, Duration::from_secs(10));
        let mut stats = MempoolObserverStats::new(Instant::now());
        let mut handle = |raw: &RawTransaction| {
            handle_mempool_tx(
                path,
                network,
                tip,
                &mut seen,
                &mut unmatched,
                &mut stats,
                raw,
                &|event| events.borrow_mut().push(event),
            )
        };
        handle(&ironwood_payment(receiver(1), 50_000));
        assert!(events.borrow().is_empty());
        let payout = ironwood_payment(receiver(0), 100_000);
        handle(&payout);

        assert!(events.into_inner().is_empty());
        let count: u32 = conn
            .query_row(
                "SELECT COUNT(*) FROM ironwood_received_notes WHERE one_time_key_id IS NOT NULL",
                [],
                |row| row.get(0),
            )
            .unwrap();
        assert_eq!(count, 0);
    }
}
