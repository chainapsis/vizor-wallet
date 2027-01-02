//! lightwalletd transport and gRPC download helpers for the sync
//! engine.
//!
//! Everything in this module is an `async` call that talks to the
//! lightwalletd backend via tonic: opening the gRPC channel (TLS for
//! `https://`, plaintext for local `http://` regtest), pulling down the
//! sapling + orchard subtree roots, and streaming compact blocks for
//! one scan batch. The orchestration loop in `sync_engine::mod`
//! treats this module as its network edge — it calls the helpers
//! here, hands their outputs to librustzcash (`put_*_subtree_roots`,
//! `scan_cached_blocks`), and never talks to tonic itself.
//!
//! Error mapping is kept local: every call site wraps tonic / parsing
//! failures into `SyncError::net` or `SyncError::parse`, so the outer
//! loop only ever deals with the typed `SyncError` taxonomy.

use std::{future::Future, time::Duration};

use futures::{Stream, StreamExt};
use http::Uri;
use hyper_util::client::legacy::connect::HttpConnector;
use rusqlite::{Connection, OptionalExtension};
use tonic::{
    transport::{Channel, ClientTlsConfig, Endpoint},
    Request, Response, Status,
};
use tower_service::Service;
use zcash_client_backend::{
    data_api::{chain::CommitmentTreeRoot, WalletCommitmentTrees},
    proto::compact_formats::CompactBlock,
    proto::ironwood::IronwoodProjection,
    proto::service::{
        self, compact_tx_streamer_client::CompactTxStreamerClient, BlockId, BlockRange, ChainSpec,
        Empty, GetAddressUtxosArg, GetAddressUtxosReply, GetSubtreeRootsArg, LightdInfo,
        RawTransaction, SendResponse, TransparentAddressBlockFilter, TreeState, TxFilter,
    },
};
use zcash_primitives::{block::BlockHash, transaction::TxId};
use zcash_protocol::consensus::{BlockHeight, NetworkUpgrade, Parameters};

use crate::wallet::{
    db::{open_readonly_conn_with_timeout, with_wallet_db_write_lock, SYNC_DB_BUSY_TIMEOUT},
    network::WalletNetwork,
};

use super::block_source::MemoryBlockSource;
use super::{elapsed, SyncError, WalletDatabase};

pub(super) mod dispatch_signal;
pub(super) mod transparent_lookup;

const LIGHTWALLETD_CONNECT_TIMEOUT: Duration = Duration::from_secs(10);
const LIGHTWALLETD_UNARY_RPC_TIMEOUT: Duration = Duration::from_secs(20);
const LIGHTWALLETD_STREAM_START_TIMEOUT: Duration = Duration::from_secs(20);
const LIGHTWALLETD_STREAM_IDLE_TIMEOUT: Duration = Duration::from_secs(30);
/// HTTP/2 pings on a sync session's direct block connection while it has
/// streams open. A connection that stops answering closes about the interval
/// plus the timeout after its last frame, and the channel reconnects for the
/// next request. Requests already in flight still end at their own deadlines;
/// the pings spare the ones sent after that, which would otherwise each wait
/// out a deadline on the dead connection. The timeout leaves room for an
/// acknowledgement queued behind batch data on a slow link. Only a
/// multi-threaded runtime pings ([`keep_alive_fits_runtime`]).
const DIRECT_BLOCK_KEEP_ALIVE_INTERVAL: Duration = Duration::from_secs(15);
const DIRECT_BLOCK_KEEP_ALIVE_TIMEOUT: Duration = Duration::from_secs(20);
/// The longest a direct block connection may take to open. The connect
/// timeout covers only TCP: name resolution comes before it and the TLS
/// handshake after it, so a network that accepts the connection and drops the
/// handshake would otherwise hold the sync loop for as long as the OS retries.
const DIRECT_BLOCK_OPEN_TIMEOUT: Duration = Duration::from_secs(20);

/// The shortest timeout above. A request that fails sooner did not time out.
pub(super) const SHORTEST_LIGHTWALLETD_TIMEOUT: Duration = LIGHTWALLETD_CONNECT_TIMEOUT;
const _: () = assert!(
    SHORTEST_LIGHTWALLETD_TIMEOUT.as_millis() <= LIGHTWALLETD_UNARY_RPC_TIMEOUT.as_millis()
        && SHORTEST_LIGHTWALLETD_TIMEOUT.as_millis()
            <= LIGHTWALLETD_STREAM_START_TIMEOUT.as_millis()
        && SHORTEST_LIGHTWALLETD_TIMEOUT.as_millis()
            <= LIGHTWALLETD_STREAM_IDLE_TIMEOUT.as_millis()
);

const SLOW_DOWNLOAD_PREFIX: &str = "get_block_range: endpoint download too slow";

/// A network-body budget independent of local scanning and DB time. The
/// initial allowance tolerates cold connections and small batches; bytes
/// received buy additional time so a large block is not mistaken for a stalled
/// server. A ceiling still bounds trickling arbitrarily large responses.
#[derive(Clone, Copy)]
struct DownloadBudget {
    grace: Duration,
    min_bytes_per_second: u64,
    ceiling: Duration,
}

impl DownloadBudget {
    const FOREGROUND: Self = Self {
        grace: Duration::from_secs(60),
        min_bytes_per_second: 4 * 1024,
        ceiling: Duration::from_secs(5 * 60),
    };

    fn allowance(self, byte_count: usize) -> Duration {
        let transfer =
            Duration::from_secs_f64(byte_count as f64 / self.min_bytes_per_second.max(1) as f64);
        self.grace.saturating_add(transfer).min(self.ceiling)
    }
}

pub(super) fn is_slow_endpoint_error(error: &SyncError) -> bool {
    matches!(error, SyncError::Network(message) if message.starts_with(SLOW_DOWNLOAD_PREFIX))
}

fn slow_download_error() -> SyncError {
    SyncError::net(format!(
        "{SLOW_DOWNLOAD_PREFIX}: sustained transfer budget exceeded"
    ))
}

fn timed_request<T>(message: T, timeout: Duration) -> Request<T> {
    let mut request = Request::new(message);
    request.set_timeout(timeout);
    request
}

fn timeout_status(label: &str, timeout: Duration) -> Status {
    Status::deadline_exceeded(format!("{label}: timed out after {}s", timeout.as_secs()))
}

fn status_to_network_error(label: &str, status: Status) -> SyncError {
    SyncError::net(format!("{label}: {status}"))
}

pub(super) fn ironwood_sync_enabled(network: WalletNetwork, height: BlockHeight) -> bool {
    network.is_nu_active(NetworkUpgrade::Nu6_3, height)
}

pub(super) fn hybrid_sync_enabled(network: WalletNetwork, height: BlockHeight) -> bool {
    network.hybrid_domain().is_some() && network.is_nu_active(NetworkUpgrade::Nu9, height)
}

/// `payloads` is whether to ask for everyone's post-quantum payloads.
fn compact_block_pool_types(
    network: WalletNetwork,
    end_height: BlockHeight,
    payloads: bool,
) -> Vec<i32> {
    if !ironwood_sync_enabled(network, end_height) {
        return Vec::new();
    }
    let mut pools = vec![
        service::PoolType::Sapling as i32,
        service::PoolType::Orchard as i32,
        service::PoolType::Ironwood as i32,
    ];
    if payloads && hybrid_sync_enabled(network, end_height) {
        pools.push(service::PoolType::IronwoodOpaquePayloads as i32);
    }
    pools
}

async fn require_nu9_support(
    client: &mut CompactTxStreamerClient<Channel>,
) -> Result<(), SyncError> {
    let info = get_lightd_info(client).await?;
    zcash_client_backend::sync::require_nu9_support(&info)
        .map_err(|e| status_to_network_error("get_lightd_info", e))
}

fn validate_scan_block(
    network: WalletNetwork,
    end: BlockHeight,
    payloads: bool,
    block: &CompactBlock,
) -> Result<(), SyncError> {
    if network.is_nu_active(NetworkUpgrade::Nu9, end) {
        zcash_client_backend::sync::validate_ironwood_projection(
            block,
            if payloads && hybrid_sync_enabled(network, end) {
                IronwoodProjection::CompactWithPayloads
            } else {
                IronwoodProjection::Compact
            },
        )
        .map_err(|e| SyncError::parse(format!("NU9 compact block {}: {e}", block.height)))?;
    }
    Ok(())
}

async fn await_tonic_response<T, F>(label: &str, timeout: Duration, future: F) -> Result<T, Status>
where
    F: Future<Output = Result<Response<T>, Status>>,
{
    match tokio::time::timeout(timeout, future).await {
        Ok(Ok(response)) => Ok(response.into_inner()),
        Ok(Err(status)) => Err(status),
        Err(_) => Err(timeout_status(label, timeout)),
    }
}

/// A gRPC service the lookup helpers can call through: the lightwalletd
/// channel, or the channel under a [`dispatch_signal::DispatchSignalService`].
pub(crate) trait LwdService:
    tonic::client::GrpcService<
        tonic::body::Body,
        Error: Into<tonic::codegen::StdError>,
        ResponseBody: http_body::Body<
            Data = bytes::Bytes,
            Error: Into<tonic::codegen::StdError> + Send,
        > + Send
                          + 'static,
    > + Send
{
}

impl<T> LwdService for T where
    T: tonic::client::GrpcService<
            tonic::body::Body,
            Error: Into<tonic::codegen::StdError>,
            ResponseBody: http_body::Body<
                Data = bytes::Bytes,
                Error: Into<tonic::codegen::StdError> + Send,
            > + Send
                              + 'static,
        > + Send
{
}

async fn await_tonic_stream<T, F>(
    label: &str,
    timeout: Duration,
    future: F,
) -> Result<tonic::Streaming<T>, Status>
where
    F: Future<Output = Result<Response<tonic::Streaming<T>>, Status>>,
{
    match tokio::time::timeout(timeout, future).await {
        Ok(Ok(response)) => Ok(response.into_inner()),
        Ok(Err(status)) => Err(status),
        Err(_) => Err(timeout_status(label, timeout)),
    }
}

type AddressUtxoStream = tonic::Streaming<GetAddressUtxosReply>;

async fn await_address_utxo_stream<F>(
    timeout: Duration,
    future: F,
) -> Result<AddressUtxoStream, SyncError>
where
    F: Future<Output = Result<Response<AddressUtxoStream>, Status>>,
{
    await_tonic_stream("get_address_utxos_stream", timeout, future)
        .await
        .map_err(|e| status_to_network_error("get_address_utxos_stream", e))
}

// Server-streaming calls intentionally use plain `Request::new` at
// their call sites. A `grpc-timeout` header would bound the whole
// stream lifetime; here we only bound stream start and per-message idle
// waits locally.

/// Opens a tonic gRPC channel to the given lightwalletd URL and
/// returns a `CompactTxStreamerClient`.
///
/// Ensures the process-wide rustls `CryptoProvider` is installed
/// before any TLS work. This is normally done by `init_app()` on
/// the Flutter/FRB path, but Android background preparation JNI can reach this
/// function on a cold background wake *before* `init_app()` ever ran. Without
/// the `Once` guard here, rustls 0.23+ panics with "no
/// process-level CryptoProvider installed" on the first handshake.
pub(crate) async fn open_lwd_channel(
    lightwalletd_url: &str,
) -> Result<CompactTxStreamerClient<Channel>, SyncError> {
    open_lwd_channel_for_route(lightwalletd_url, false, || false).await
}

/// Opens a channel whose Tor wait stops when the caller stops. Pass a flag
/// scoped to the work in hand: the process-wide sync cancel stays set between
/// sessions, so an unrelated channel open must not read it.
pub(crate) async fn open_lwd_channel_with_cancel(
    lightwalletd_url: &str,
    cancelled: impl Fn() -> bool,
) -> Result<CompactTxStreamerClient<Channel>, SyncError> {
    open_lwd_channel_for_route(lightwalletd_url, false, cancelled).await
}

/// The transport [`open_lwd_channel`] wraps, for lookups that layer a
/// dispatch signal over it.
pub(crate) async fn open_lwd_transport(lightwalletd_url: &str) -> Result<Channel, SyncError> {
    open_lwd_transport_for_route(lightwalletd_url, false, || false).await
}

/// The transport [`open_lwd_channel_with_cancel`] wraps.
pub(crate) async fn open_lwd_transport_with_cancel(
    lightwalletd_url: &str,
    cancelled: impl Fn() -> bool,
) -> Result<Channel, SyncError> {
    open_lwd_transport_for_route(lightwalletd_url, false, cancelled).await
}

/// Opens an isolated Tor circuit when Tor is enabled. Direct mode retains its
/// normal direct transport. Use this for transaction broadcasts that must not
/// share a Tor circuit with other wallet activity.
pub(crate) async fn open_isolated_lwd_channel(
    lightwalletd_url: &str,
) -> Result<CompactTxStreamerClient<Channel>, SyncError> {
    open_lwd_channel_for_route(lightwalletd_url, true, || false).await
}

/// The transport [`open_isolated_lwd_channel`] wraps, for broadcasts that
/// layer [`send_transaction_signalling`] over it.
pub(crate) async fn open_isolated_lwd_transport(
    lightwalletd_url: &str,
) -> Result<Channel, SyncError> {
    open_lwd_transport_for_route(lightwalletd_url, true, || false).await
}

/// [`open_isolated_lwd_transport`] that stops waiting for the route once
/// `cancelled` reports true, for a user-started request that a lock or a
/// destructive wallet change must not wait out, and for a sync attempt
/// retrying on a fresh circuit.
pub(crate) async fn open_isolated_lwd_transport_until(
    lightwalletd_url: &str,
    cancelled: impl Fn() -> bool,
) -> Result<Channel, SyncError> {
    open_lwd_transport_for_route(lightwalletd_url, true, cancelled).await
}

/// Opens a lightwalletd channel that is always direct, bypassing the
/// process-wide route policy entirely.
///
/// This is the transport for iOS background migration work, and it is pinned
/// direct as a product decision: Tor covers the app's foreground traffic, and
/// a background pass never brings Tor up or borrows the foreground's client —
/// a launch where Dart never ran has no client, and a warm process may drop
/// its client at any moment. Routing background work through the policy would
/// therefore only convert it into failures whenever Tor is on. It uses a
/// plain connector rather than the leased one, so a foreground toggle to Tor
/// does not abort a background broadcast already in flight.
///
/// Nothing in the foreground may use this: every foreground path goes through
/// [`open_lwd_channel`] or [`open_isolated_lwd_channel`], which respect the
/// user's chosen route and fail closed while Tor is starting or broken. The
/// one foreground exception, a sync session's bulk block download, has its
/// own opener, [`open_block_download_lwd_transport`].
pub(crate) async fn open_background_direct_lwd_channel(
    lightwalletd_url: &str,
) -> Result<CompactTxStreamerClient<Channel>, SyncError> {
    open_background_direct_lwd_transport(lightwalletd_url)
        .await
        .map(CompactTxStreamerClient::new)
}

/// The same background-only direct route, exposed so a transparent gate can
/// release its dispatch lease at hand-off to this transport.
pub(crate) async fn open_background_direct_lwd_transport(
    lightwalletd_url: &str,
) -> Result<Channel, SyncError> {
    open_unleased_direct_transport(lightwalletd_url, false).await
}

/// Opens the direct transport a sync session downloads its compact blocks on
/// while Tor is on and the session's download is large.
///
/// Compact blocks are public, and one Tor circuit would take hours to deliver
/// a restore. Only main-scan batches use this transport: `GetBlockRange` and
/// the `GetTreeState` before a batch that does not start at a compiled
/// checkpoint, by height or by the first block's predecessor hash, with
/// `GetBlock` for that hash when the first block does not carry it. Every
/// other request of the session stays on the Tor route, which
/// the session opens first, so a Tor route that is still starting or broken
/// still stops the sync. Like the background opener it skips the direct-route
/// lease, which exists to abort clearnet traffic once Tor is desired. It never
/// dials an onion service ([`block_download_can_go_direct`]).
pub(crate) async fn open_block_download_lwd_transport(
    lightwalletd_url: &str,
) -> Result<Channel, SyncError> {
    if !block_download_can_go_direct(lightwalletd_url) {
        return Err(SyncError::net(
            "an onion lightwalletd is reachable only over Tor",
        ));
    }
    tokio::time::timeout(
        DIRECT_BLOCK_OPEN_TIMEOUT,
        open_unleased_direct_transport(lightwalletd_url, keep_alive_fits_runtime()),
    )
    .await
    .unwrap_or_else(|_| {
        Err(SyncError::net(format!(
            "direct block connection did not open in {}s",
            DIRECT_BLOCK_OPEN_TIMEOUT.as_secs()
        )))
    })
}

/// Whether a sync session may download its blocks from `lightwalletd_url`
/// directly. An onion service is reachable only over Tor, and dialing one
/// directly would send its name to the system resolver. The fully qualified
/// spelling, with a trailing dot, names the same service.
pub(crate) fn block_download_can_go_direct(lightwalletd_url: &str) -> bool {
    Endpoint::from_shared(lightwalletd_url.to_string()).is_ok_and(|endpoint| {
        !endpoint.uri().host().is_some_and(|host| {
            host.trim_end_matches('.')
                .to_ascii_lowercase()
                .ends_with(".onion")
        })
    })
}

/// Whether the direct block connection may ping on the current runtime. Its
/// connection task runs on the runtime that opens it, and hyper checks the
/// ping deadline before it reads the reply. The single-threaded runtime of
/// background migration preparation scans each batch on that thread, so a
/// scan longer than the timeout would close a healthy connection.
fn keep_alive_fits_runtime() -> bool {
    tokio::runtime::Handle::current().runtime_flavor() == tokio::runtime::RuntimeFlavor::MultiThread
}

async fn open_unleased_direct_transport(
    lightwalletd_url: &str,
    keep_alive: bool,
) -> Result<Channel, SyncError> {
    static RUSTLS_INIT: std::sync::Once = std::sync::Once::new();
    RUSTLS_INIT.call_once(|| {
        let _ = rustls::crypto::ring::default_provider().install_default();
    });

    let endpoint = Endpoint::from_shared(lightwalletd_url.to_string())
        .map_err(|e| SyncError::net(format!("invalid URL: {e}")))?
        .connect_timeout(LIGHTWALLETD_CONNECT_TIMEOUT);
    let endpoint = if keep_alive {
        endpoint
            .http2_keep_alive_interval(DIRECT_BLOCK_KEEP_ALIVE_INTERVAL)
            .keep_alive_timeout(DIRECT_BLOCK_KEEP_ALIVE_TIMEOUT)
            .keep_alive_while_idle(false)
    } else {
        endpoint
    };
    let endpoint = if lightwalletd_url.starts_with("https://") {
        endpoint
            .tls_config(ClientTlsConfig::new().with_webpki_roots())
            .map_err(|e| SyncError::net(format!("TLS error: {e}")))?
    } else {
        endpoint
    };
    let channel = endpoint
        .connect()
        .await
        .map_err(|e| SyncError::net(format!("gRPC connect failed: {e}")))?;
    Ok(channel)
}

async fn open_lwd_channel_for_route(
    lightwalletd_url: &str,
    isolated: bool,
    cancelled: impl Fn() -> bool,
) -> Result<CompactTxStreamerClient<Channel>, SyncError> {
    open_lwd_transport_for_route(lightwalletd_url, isolated, cancelled)
        .await
        .map(CompactTxStreamerClient::new)
}

async fn open_lwd_transport_for_route(
    lightwalletd_url: &str,
    isolated: bool,
    cancelled: impl Fn() -> bool,
) -> Result<Channel, SyncError> {
    static RUSTLS_INIT: std::sync::Once = std::sync::Once::new();
    RUSTLS_INIT.call_once(|| {
        let _ = rustls::crypto::ring::default_provider().install_default();
    });

    let endpoint = Endpoint::from_shared(lightwalletd_url.to_string())
        .map_err(|e| SyncError::net(format!("invalid URL: {e}")))?
        .connect_timeout(LIGHTWALLETD_CONNECT_TIMEOUT);
    if let Some(tor_client) = crate::network_privacy::tor_client_for_route(isolated, cancelled)
        .await
        .map_err(|e| SyncError::net(format!("network privacy blocked lightwalletd: {e}")))?
    {
        let allow_onion_services = endpoint_allows_onion_services(&endpoint);
        return tor_client
            .connect_lightwalletd_channel(endpoint.uri().clone(), allow_onion_services)
            .await
            .map_err(|e| SyncError::net(format!("Tor gRPC connect failed: {e}")));
    }
    let endpoint = if lightwalletd_url.starts_with("https://") {
        endpoint
            .tls_config(ClientTlsConfig::new().with_webpki_roots())
            .map_err(|e| SyncError::net(format!("TLS error: {e}")))?
    } else {
        endpoint
    };
    endpoint
        .connect_with_connector(DirectRouteConnector::new())
        .await
        .map_err(|e| SyncError::net(format!("gRPC connect failed: {e}")))
}

#[derive(Clone)]
pub(super) struct DirectRouteConnector {
    inner: HttpConnector,
}

impl DirectRouteConnector {
    pub(super) fn new() -> Self {
        let mut inner = HttpConnector::new();
        inner.enforce_http(false);
        // Tonic applies the endpoint's `tcp_nodelay` (enabled by default) only
        // to its own connector, while hyper-util defaults to Nagle enabled.
        // Direct mode must keep the transport behaviour it had before the
        // route lease was interposed.
        inner.set_nodelay(true);
        Self { inner }
    }
}

impl Service<Uri> for DirectRouteConnector {
    type Response =
        crate::network_privacy::DirectRouteIo<hyper_util::rt::TokioIo<tokio::net::TcpStream>>;
    type Error = Box<dyn std::error::Error + Send + Sync>;
    type Future =
        std::pin::Pin<Box<dyn Future<Output = Result<Self::Response, Self::Error>> + Send>>;

    fn poll_ready(
        &mut self,
        cx: &mut std::task::Context<'_>,
    ) -> std::task::Poll<Result<(), Self::Error>> {
        self.inner
            .poll_ready(cx)
            .map(|result| result.map_err(|error| Box::new(error) as Self::Error))
    }

    fn call(&mut self, uri: Uri) -> Self::Future {
        let future = self.inner.call(uri);
        let route = crate::network_privacy::DirectRouteLease::new();
        Box::pin(async move {
            let mut future = Box::pin(future);
            let connected = std::future::poll_fn(|cx| {
                route.poll(cx, |cx| match future.as_mut().poll(cx) {
                    std::task::Poll::Ready(Ok(connected)) => std::task::Poll::Ready(Ok(connected)),
                    std::task::Poll::Ready(Err(error)) => {
                        std::task::Poll::Ready(Err(Box::new(error) as Self::Error))
                    }
                    std::task::Poll::Pending => std::task::Poll::Pending,
                })
            })
            .await?;
            Ok(route.into_io(connected))
        })
    }
}

fn endpoint_allows_onion_services(endpoint: &Endpoint) -> bool {
    endpoint
        .uri()
        .host()
        .is_some_and(|host| host.to_ascii_lowercase().ends_with(".onion"))
}

/// Return the current chain tip with a bounded response wait.
pub(crate) async fn get_latest_block(
    client: &mut CompactTxStreamerClient<Channel>,
) -> Result<BlockId, SyncError> {
    await_tonic_response(
        "get_latest_block",
        LIGHTWALLETD_UNARY_RPC_TIMEOUT,
        client.get_latest_block(timed_request(
            ChainSpec::default(),
            LIGHTWALLETD_UNARY_RPC_TIMEOUT,
        )),
    )
    .await
    .map_err(|e| status_to_network_error("get_latest_block", e))
}

/// Return server metadata (`GetLightdInfo`) with a bounded response wait.
pub(crate) async fn get_lightd_info(
    client: &mut CompactTxStreamerClient<Channel>,
) -> Result<LightdInfo, SyncError> {
    get_lightd_info_with_timeout(client, LIGHTWALLETD_UNARY_RPC_TIMEOUT).await
}

/// Return server metadata (`GetLightdInfo`) with a caller-chosen timeout.
pub(crate) async fn get_lightd_info_with_timeout(
    client: &mut CompactTxStreamerClient<Channel>,
    timeout: Duration,
) -> Result<LightdInfo, SyncError> {
    await_tonic_response(
        "get_lightd_info",
        timeout,
        client.get_lightd_info(timed_request(Empty {}, timeout)),
    )
    .await
    .map_err(|e| status_to_network_error("get_lightd_info", e))
}

/// Fetch and validate the hash of one compact block.
///
/// This is the fallback for conforming lightwalletd servers that omit the
/// optional hash in a `GetLatestBlock` response. A server that also omits
/// [`CompactBlock::hash`] cannot safely prove tip continuity, so this helper
/// returns an incompatibility error.
pub(crate) async fn get_compact_block_hash(
    client: &mut CompactTxStreamerClient<Channel>,
    height: u64,
) -> Result<BlockHash, SyncError> {
    let block = await_tonic_response(
        "get_block",
        LIGHTWALLETD_UNARY_RPC_TIMEOUT,
        client.get_block(timed_request(
            BlockId {
                height,
                hash: vec![],
            },
            LIGHTWALLETD_UNARY_RPC_TIMEOUT,
        )),
    )
    .await
    .map_err(|e| status_to_network_error("get_block", e))?;

    validate_compact_block_hash(height, &block)
}

fn validate_compact_block_hash(
    requested_height: u64,
    block: &CompactBlock,
) -> Result<BlockHash, SyncError> {
    if block.height != requested_height {
        return Err(SyncError::net(format!(
            "get_block returned height {} while requesting {requested_height}",
            block.height,
        )));
    }
    BlockHash::try_from_slice(&block.hash).ok_or_else(|| {
        SyncError::net(format!(
            "get_block returned a {}-byte hash at height {requested_height}",
            block.hash.len(),
        ))
    })
}

/// Return the note commitment tree state for a block with a bounded
/// response wait.
pub(super) async fn get_tree_state(
    client: &mut CompactTxStreamerClient<Channel>,
    height: u64,
) -> Result<TreeState, SyncError> {
    request_tree_state(
        client,
        BlockId {
            height,
            hash: vec![],
        },
    )
    .await
}

/// Return the note commitment tree state for an exact block identity. Pinning
/// by hash prevents a load-balanced lightwalletd from pairing compact blocks
/// from one reorg branch with a same-height tree state from another.
pub(super) async fn get_tree_state_for_block(
    client: &mut CompactTxStreamerClient<Channel>,
    mut hash: Vec<u8>,
) -> Result<TreeState, SyncError> {
    // CompactBlock hashes use protocol byte order. The reference Go
    // lightwalletd GetTreeState implementation expects display byte order for
    // hash-only lookups, and gives height precedence whenever both fields are
    // populated. Reverse the hash and leave height unset so this lookup is
    // actually pinned to the compact block's predecessor.
    hash.reverse();
    request_tree_state(client, BlockId { height: 0, hash }).await
}

async fn request_tree_state(
    client: &mut CompactTxStreamerClient<Channel>,
    block: BlockId,
) -> Result<TreeState, SyncError> {
    await_tonic_response(
        "get_tree_state",
        LIGHTWALLETD_UNARY_RPC_TIMEOUT,
        client.get_tree_state(timed_request(block, LIGHTWALLETD_UNARY_RPC_TIMEOUT)),
    )
    .await
    .map_err(|e| status_to_network_error("get_tree_state", e))
}

/// Submit a raw transaction with a bounded response wait.
pub(crate) async fn send_transaction_with_status(
    client: &mut CompactTxStreamerClient<Channel>,
    data: &[u8],
) -> Result<SendResponse, Status> {
    await_tonic_response(
        "send_transaction",
        LIGHTWALLETD_UNARY_RPC_TIMEOUT,
        client.send_transaction(timed_request(
            RawTransaction {
                data: data.to_vec(),
                height: 0,
            },
            LIGHTWALLETD_UNARY_RPC_TIMEOUT,
        )),
    )
    .await
}

/// Like [`send_transaction_with_status`], over `transport`, firing
/// `dispatched` once the request body has been handed to the connection.
pub(crate) async fn send_transaction_signalling(
    transport: Channel,
    data: &[u8],
    dispatched: dispatch_signal::Dispatched,
) -> Result<SendResponse, Status> {
    let mut client = CompactTxStreamerClient::new(dispatch_signal::DispatchSignalService::new(
        transport, dispatched,
    ));
    await_tonic_response(
        "send_transaction",
        LIGHTWALLETD_UNARY_RPC_TIMEOUT,
        client.send_transaction(timed_request(
            RawTransaction {
                data: data.to_vec(),
                height: 0,
            },
            LIGHTWALLETD_UNARY_RPC_TIMEOUT,
        )),
    )
    .await
}

/// Submit a raw transaction with a bounded response wait and map tonic
/// errors into the sync error taxonomy.
pub(crate) async fn send_transaction(
    client: &mut CompactTxStreamerClient<Channel>,
    data: &[u8],
) -> Result<SendResponse, SyncError> {
    send_transaction_with_status(client, data)
        .await
        .map_err(|e| status_to_network_error("send_transaction", e))
}

/// Open the deprecated transparent-address transaction stream with a
/// bounded wait for response headers. Individual stream messages must
/// still be read with [`next_stream_message`] to bound an idle stream.
///
/// It discloses `address`; lanes reach it only through
/// [`transparent_lookup::TransparentLookupGate`].
async fn get_taddress_txids<T: LwdService>(
    client: &mut CompactTxStreamerClient<T>,
    address: String,
    start_height: u64,
    end_height: u64,
) -> Result<tonic::Streaming<RawTransaction>, SyncError> {
    await_tonic_stream(
        "get_taddress_txids",
        LIGHTWALLETD_STREAM_START_TIMEOUT,
        client.get_taddress_txids(Request::new(TransparentAddressBlockFilter {
            address,
            range: Some(BlockRange {
                start: Some(BlockId {
                    height: start_height,
                    hash: vec![],
                }),
                end: Some(BlockId {
                    height: end_height,
                    hash: vec![],
                }),
                pool_types: vec![],
            }),
        })),
    )
    .await
    .map_err(|e| status_to_network_error("get_taddress_txids", e))
}

/// Open a transparent UTXO stream with a bounded wait for response headers.
/// Callers should read individual messages with [`next_stream_message`] so a
/// stalled lightwalletd stream cannot pin the sync loop indefinitely.
///
/// It discloses `addresses`; lanes reach it only through
/// [`transparent_lookup::TransparentLookupGate`].
async fn get_address_utxos_stream<T: LwdService>(
    client: &mut CompactTxStreamerClient<T>,
    addresses: Vec<String>,
    start_height: BlockHeight,
) -> Result<AddressUtxoStream, SyncError> {
    await_address_utxo_stream(
        LIGHTWALLETD_STREAM_START_TIMEOUT,
        client.get_address_utxos_stream(Request::new(GetAddressUtxosArg {
            addresses,
            start_height: u32::from(start_height) as u64,
            max_entries: 0,
        })),
    )
    .await
}

/// Public, txid-disclosing `GetTransaction`. Lanes reach it only through
/// [`transparent_lookup::TransparentLookupGate`].
async fn get_transaction_payload<T: LwdService>(
    client: &mut CompactTxStreamerClient<T>,
    txid: TxId,
) -> Result<RawTransaction, Status> {
    const TIMEOUT: Duration = Duration::from_secs(20);
    let mut request = Request::new(TxFilter {
        block: None,
        index: 0,
        hash: txid.as_ref().to_vec(),
    });
    request.set_timeout(TIMEOUT);
    tokio::time::timeout(TIMEOUT, client.get_transaction(request))
        .await
        .map_err(|_| Status::deadline_exceeded("get_transaction_payload timed out"))?
        .map(|response| response.into_inner())
}

async fn await_stream_message<T, F>(
    label: &str,
    timeout: Duration,
    future: F,
) -> Result<Option<T>, SyncError>
where
    F: Future<Output = Result<Option<T>, Status>>,
{
    match tokio::time::timeout(timeout, future).await {
        Ok(Ok(message)) => Ok(message),
        Ok(Err(status)) => Err(status_to_network_error(label, status)),
        Err(_) => Err(SyncError::net(format!(
            "{label}: timed out after {}s waiting for next message",
            timeout.as_secs()
        ))),
    }
}

/// Read the next server-streaming message with a bounded idle wait.
/// `Ok(None)` remains the server's normal EOF signal.
pub(crate) async fn next_stream_message<T>(
    stream: &mut tonic::Streaming<T>,
    label: &str,
) -> Result<Option<T>, SyncError> {
    await_stream_message(label, LIGHTWALLETD_STREAM_IDLE_TIMEOUT, stream.message()).await
}

fn first_missing_subtree_root(
    conn: &Connection,
    pool: &str,
    before_index: u64,
) -> Result<Option<u64>, SyncError> {
    conn.query_row(
        &format!(
            "SELECT MIN(shard_index) FROM {pool}_tree_shards
             WHERE subtree_end_height IS NULL AND shard_index < ?1"
        ),
        [before_index],
        |row| row.get(0),
    )
    .map_err(|e| SyncError::db(format!("{pool} missing subtree roots: {e}")))
}

/// Keep the overlap at the second-to-last stored shard for reorg recovery.
/// Local scanning can create multiple shard rows without completion heights,
/// so start earlier if a completed shard before the overlap needs its root.
/// The overlap already covers the highest shard, complete or partial.
pub(super) fn next_subtree_index(conn: &Connection, pool: &str) -> Result<u64, SyncError> {
    let overlap = conn
        .query_row(
            &format!(
                "SELECT shard_index FROM {pool}_tree_shards ORDER BY shard_index DESC LIMIT 1 OFFSET 1"
            ),
            [],
            |row| row.get(0),
        )
        .optional()
        .map_err(|e| SyncError::db(format!("{pool} shard roots: {e}")))?
        .unwrap_or(0);
    Ok(first_missing_subtree_root(conn, pool, overlap)?.unwrap_or(overlap))
}

fn next_subtree_indices(db_path: &str, ironwood: bool) -> Result<(u64, u64, u64), SyncError> {
    let conn = open_readonly_conn_with_timeout(db_path, Some(SYNC_DB_BUSY_TIMEOUT))
        .map_err(SyncError::db)?;
    Ok((
        next_subtree_index(&conn, "sapling")?,
        next_subtree_index(&conn, "orchard")?,
        if ironwood {
            next_subtree_index(&conn, "ironwood")?
        } else {
            0
        },
    ))
}

/// Limit skipping to short catch-ups. A catch-up can still complete multiple
/// shards, which the next sync must check for missing completion heights.
const SUBTREE_ROOTS_SKIP_MAX_GAP: u32 = 1_000;

/// How far below the scanned tip the newest stored root must end before a
/// sync may rely on it. A reorg the wallet can recover from cannot reach it,
/// so the download's overlap would return the same root.
const SUBTREE_ROOT_SETTLED_DEPTH: u32 = 100;

/// One pool's stored roots against the wallet's tree after its last
/// scanned block.
#[derive(Clone, Copy, Debug, PartialEq)]
struct PoolRoots {
    /// Leaves in the wallet's tree after its last scanned block.
    tree_size: u32,
    /// One past the highest index with a downloaded root.
    rooted_shard_limit: u64,
    /// End height of the newest downloaded root.
    latest_root_end: Option<u32>,
}

/// Whether a download could add or change nothing the sync uses. Only a
/// first attempt on a fully scanned wallet with a short gap qualifies, and
/// only while every shard the wallet has completed has its root and the
/// newest root is settled. The first sync after a shard completes downloads
/// as before, so its end height still reaches note stabilization.
fn subtree_roots_settled(
    max_scanned: u32,
    fully_scanned: u32,
    tip: u32,
    pools: &[PoolRoots],
) -> bool {
    const SHARD_HEIGHT: u8 = zcash_client_backend::data_api::ORCHARD_SHARD_HEIGHT;
    const _: () = assert!(
        zcash_client_backend::data_api::SAPLING_SHARD_HEIGHT == SHARD_HEIGHT
            && zcash_client_backend::data_api::IRONWOOD_SHARD_HEIGHT == SHARD_HEIGHT
    );
    fully_scanned == max_scanned
        && tip.saturating_sub(max_scanned) <= SUBTREE_ROOTS_SKIP_MAX_GAP
        && pools.iter().all(|pool| {
            u64::from(pool.tree_size) >> SHARD_HEIGHT <= pool.rooted_shard_limit
                && pool.latest_root_end.is_some_and(|end| {
                    max_scanned >= end.saturating_add(SUBTREE_ROOT_SETTLED_DEPTH)
                })
        })
}

/// Reads [`subtree_roots_settled`]'s inputs for the pools the sync covers.
/// A wallet with no scanned block, or a pool without a tree size or root,
/// never qualifies.
fn stored_subtree_roots_settled(
    db_path: &str,
    db: &WalletDatabase,
    network: WalletNetwork,
    tip: BlockHeight,
) -> Result<bool, SyncError> {
    use zcash_client_backend::data_api::WalletRead;
    let (Some(max), Some(full)) = (
        db.block_max_scanned()
            .map_err(|e| SyncError::db(format!("block_max_scanned: {e}")))?,
        db.block_fully_scanned()
            .map_err(|e| SyncError::db(format!("block_fully_scanned: {e}")))?,
    ) else {
        return Ok(false);
    };
    let conn = open_readonly_conn_with_timeout(db_path, Some(SYNC_DB_BUSY_TIMEOUT))
        .map_err(SyncError::db)?;
    let mut pools = vec![
        ("sapling", max.sapling_tree_size()),
        ("orchard", max.orchard_tree_size()),
    ];
    if ironwood_sync_enabled(network, tip) {
        pools.push(("ironwood", max.ironwood_tree_size()));
    }
    let mut states = Vec::with_capacity(pools.len());
    for (pool, tree_size) in pools {
        let Some(tree_size) = tree_size else {
            return Ok(false);
        };
        let (highest, latest_root_end): (Option<u64>, Option<u32>) = conn
            .query_row(
                &format!(
                    "SELECT MAX(shard_index), MAX(subtree_end_height) FROM {pool}_tree_shards
                     WHERE subtree_end_height IS NOT NULL"
                ),
                [],
                |row| Ok((row.get(0)?, row.get(1)?)),
            )
            .map_err(|e| SyncError::db(format!("{pool} shard roots: {e}")))?;
        let rooted_shard_limit = highest.map_or(0, |index| index + 1);
        if first_missing_subtree_root(&conn, pool, rooted_shard_limit)?.is_some() {
            return Ok(false);
        }
        states.push(PoolRoots {
            tree_size,
            rooted_shard_limit,
            latest_root_end,
        });
    }
    Ok(subtree_roots_settled(
        u32::from(max.block_height()),
        u32::from(full.block_height()),
        u32::from(tip),
        &states,
    ))
}

pub(super) struct FetchedSubtreeRoots {
    sap_start: u64,
    sapling: Vec<CommitmentTreeRoot<sapling_crypto::Node>>,
    orch_start: u64,
    orchard: Vec<CommitmentTreeRoot<orchard::tree::MerkleHashOrchard>>,
    ironwood_start: u64,
    ironwood: Option<Vec<CommitmentTreeRoot<orchard::tree::MerkleHashOrchard>>>,
}

async fn fetch_sapling_subtree_roots(
    mut client: CompactTxStreamerClient<Channel>,
    sap_start: u64,
) -> Result<Vec<CommitmentTreeRoot<sapling_crypto::Node>>, SyncError> {
    let mut stream = await_tonic_stream(
        "sapling subtree roots",
        LIGHTWALLETD_STREAM_START_TIMEOUT,
        client.get_subtree_roots(Request::new(GetSubtreeRootsArg {
            start_index: sap_start as u32,
            shielded_protocol: service::ShieldedProtocol::Sapling.into(),
            max_entries: 0,
        })),
    )
    .await
    .map_err(|e| status_to_network_error("sapling subtree roots", e))?;

    let mut roots = Vec::new();
    while let Some(root) = next_stream_message(&mut stream, "sapling subtree roots stream").await? {
        // `SubtreeRoot::root_hash` is `bytes = "vec"` in the proto,
        // not a fixed-length field. A slice expression like
        // `root_hash[..32]` would panic before `try_into()` runs if
        // the server sent fewer than 32 bytes, so convert from the
        // full buffer via `as_slice` and let `try_into` reject both
        // short and long payloads.
        let bytes: [u8; 32] = root.root_hash.as_slice().try_into().map_err(|_| {
            SyncError::parse(format!(
                "sapling subtree root: expected 32 bytes, got {}",
                root.root_hash.len()
            ))
        })?;
        let node = Option::from(sapling_crypto::Node::from_bytes(bytes))
            .ok_or_else(|| SyncError::parse("sapling subtree root: bad node bytes".to_string()))?;
        roots.push(CommitmentTreeRoot::from_parts(
            BlockHeight::from_u32(root.completing_block_height as u32),
            node,
        ));
    }
    Ok(roots)
}

async fn fetch_orchard_subtree_roots(
    mut client: CompactTxStreamerClient<Channel>,
    orch_start: u64,
) -> Result<Vec<CommitmentTreeRoot<orchard::tree::MerkleHashOrchard>>, SyncError> {
    let mut stream = await_tonic_stream(
        "orchard subtree roots",
        LIGHTWALLETD_STREAM_START_TIMEOUT,
        client.get_subtree_roots(Request::new(GetSubtreeRootsArg {
            start_index: orch_start as u32,
            shielded_protocol: service::ShieldedProtocol::Orchard.into(),
            max_entries: 0,
        })),
    )
    .await
    .map_err(|e| status_to_network_error("orchard subtree roots", e))?;

    let mut roots = Vec::new();
    while let Some(root) = next_stream_message(&mut stream, "orchard subtree roots stream").await? {
        let bytes: [u8; 32] = root.root_hash.as_slice().try_into().map_err(|_| {
            SyncError::parse(format!(
                "orchard subtree root: expected 32 bytes, got {}",
                root.root_hash.len()
            ))
        })?;
        let node = Option::from(orchard::tree::MerkleHashOrchard::from_bytes(&bytes))
            .ok_or_else(|| SyncError::parse("orchard subtree root: bad node bytes".to_string()))?;
        roots.push(CommitmentTreeRoot::from_parts(
            BlockHeight::from_u32(root.completing_block_height as u32),
            node,
        ));
    }
    Ok(roots)
}

async fn fetch_ironwood_subtree_roots(
    mut client: CompactTxStreamerClient<Channel>,
    ironwood_start: u64,
) -> Result<Vec<CommitmentTreeRoot<orchard::tree::MerkleHashOrchard>>, SyncError> {
    let mut stream = await_tonic_stream(
        "ironwood subtree roots",
        LIGHTWALLETD_STREAM_START_TIMEOUT,
        client.get_subtree_roots(Request::new(GetSubtreeRootsArg {
            start_index: ironwood_start as u32,
            shielded_protocol: service::ShieldedProtocol::Ironwood.into(),
            max_entries: 0,
        })),
    )
    .await
    .map_err(|e| status_to_network_error("ironwood subtree roots", e))?;

    let mut roots = Vec::new();
    while let Some(root) = next_stream_message(&mut stream, "ironwood subtree roots stream").await?
    {
        let bytes: [u8; 32] = root.root_hash.as_slice().try_into().map_err(|_| {
            SyncError::parse(format!(
                "ironwood subtree root: expected 32 bytes, got {}",
                root.root_hash.len()
            ))
        })?;
        let node = Option::from(orchard::tree::MerkleHashOrchard::from_bytes(&bytes))
            .ok_or_else(|| SyncError::parse("ironwood subtree root: bad node bytes".to_string()))?;
        roots.push(CommitmentTreeRoot::from_parts(
            BlockHeight::from_u32(root.completing_block_height as u32),
            node,
        ));
    }
    Ok(roots)
}

/// Fetches Sapling, Orchard, and (when enabled) Ironwood subtree roots
/// concurrently over the shared HTTP/2 channel without touching SQLite.
pub(super) async fn fetch_subtree_roots(
    client: CompactTxStreamerClient<Channel>,
    plan: SubtreeRootFetchPlan,
) -> Result<FetchedSubtreeRoots, SyncError> {
    let SubtreeRootFetchPlan {
        sap_start,
        orch_start,
        ironwood_start,
    } = plan;
    let sap_fut = fetch_sapling_subtree_roots(client.clone(), sap_start);
    let orch_fut = fetch_orchard_subtree_roots(client.clone(), orch_start);
    let ironwood_fut = async {
        match ironwood_start {
            Some(start) => Ok(Some(fetch_ironwood_subtree_roots(client, start).await?)),
            None => Ok(None),
        }
    };

    let (sapling, orchard, ironwood) = tokio::try_join!(sap_fut, orch_fut, ironwood_fut)?;
    Ok(FetchedSubtreeRoots {
        sap_start,
        sapling,
        orch_start,
        orchard,
        ironwood_start: ironwood_start.unwrap_or(0),
        ironwood,
    })
}

/// Persists previously fetched subtree roots into `db`.
pub(super) fn persist_subtree_roots(
    db: &mut WalletDatabase,
    fetched: FetchedSubtreeRoots,
) -> Result<(), SyncError> {
    log::info!(
        "[{}] sync: downloaded {} sapling subtree roots",
        elapsed(),
        fetched.sapling.len()
    );
    if !fetched.sapling.is_empty() {
        with_wallet_db_write_lock("sync_engine.put_sapling_subtree_roots", || {
            db.put_sapling_subtree_roots(fetched.sap_start, fetched.sapling.as_slice())
                .map_err(|e| SyncError::db(format!("put_sapling_subtree_roots: {e}")))
        })?;
    }

    log::info!(
        "[{}] sync: downloaded {} orchard subtree roots",
        elapsed(),
        fetched.orchard.len()
    );
    if !fetched.orchard.is_empty() {
        with_wallet_db_write_lock("sync_engine.put_orchard_subtree_roots", || {
            db.put_orchard_subtree_roots(fetched.orch_start, fetched.orchard.as_slice())
                .map_err(|e| SyncError::db(format!("put_orchard_subtree_roots: {e}")))
        })?;
    }

    if let Some(ironwood) = fetched.ironwood {
        log::info!(
            "[{}] sync: downloaded {} ironwood subtree roots",
            elapsed(),
            ironwood.len()
        );
        if !ironwood.is_empty() {
            with_wallet_db_write_lock("sync_engine.put_ironwood_subtree_roots", || {
                db.put_ironwood_subtree_roots(fetched.ironwood_start, ironwood.as_slice())
                    .map_err(|e| SyncError::db(format!("put_ironwood_subtree_roots: {e}")))
            })?;
        }
    }

    log::info!("[{}] sync: subtree roots done", elapsed());
    Ok(())
}

/// The cursor for each pool, computed before starting any network work.
pub(super) struct SubtreeRootFetchPlan {
    sap_start: u64,
    orch_start: u64,
    ironwood_start: Option<u64>,
}

/// Preserve the settled-root fast path on the first attempt. A retry or an
/// unreadable eligibility check must still download roots.
pub(super) fn prepare_subtree_root_fetch(
    db_path: &str,
    db: &WalletDatabase,
    network: WalletNetwork,
    tip: BlockHeight,
    fresh_circuit: bool,
) -> Option<SubtreeRootFetchPlan> {
    if !fresh_circuit {
        match stored_subtree_roots_settled(db_path, db, network, tip) {
            Ok(true) => {
                log::info!(
                    "[{}] sync: subtree roots settled; download skipped",
                    elapsed()
                );
                return None;
            }
            Ok(false) => {}
            Err(e) => log::warn!("[{}] sync: subtree root skip check failed: {e}", elapsed()),
        }
    }
    Some(subtree_root_fetch_plan(db_path, network, tip))
}

fn subtree_root_fetch_plan(
    db_path: &str,
    network: WalletNetwork,
    chain_tip: BlockHeight,
) -> SubtreeRootFetchPlan {
    let ironwood_enabled = ironwood_sync_enabled(network, chain_tip);
    let (sap_start, orch_start, ironwood_start) = next_subtree_indices(db_path, ironwood_enabled)
        .unwrap_or_else(|e| {
            log::warn!(
                "[{}] sync: fetching subtree roots from zero: {e}",
                elapsed()
            );
            (0, 0, 0)
        });
    if ironwood_enabled {
        log::info!(
            "[{}] sync: subtree roots start: sapling={}, orchard={}, ironwood={}",
            elapsed(),
            sap_start,
            orch_start,
            ironwood_start
        );
    } else {
        log::info!(
            "[{}] sync: subtree roots start: sapling={}, orchard={}",
            elapsed(),
            sap_start,
            orch_start
        );
    }
    SubtreeRootFetchPlan {
        sap_start,
        orch_start,
        ironwood_start: ironwood_enabled.then_some(ironwood_start),
    }
}

/// Pulls overlapping, missing and new roots without the settled-root skip.
/// Payment-link claims use this path even when normal sync could skip it.
pub(super) async fn download_subtree_roots(
    client: &mut CompactTxStreamerClient<Channel>,
    db_path: &str,
    db: &mut WalletDatabase,
    network: WalletNetwork,
    chain_tip: BlockHeight,
) -> Result<(), SyncError> {
    let plan = subtree_root_fetch_plan(db_path, network, chain_tip);
    let fetched = fetch_subtree_roots(client.clone(), plan).await?;
    persist_subtree_roots(db, fetched)
}

/// Fetches completed Ironwood subtree roots from `ironwood_start`.
pub(super) async fn download_ironwood_subtree_roots(
    client: &mut CompactTxStreamerClient<Channel>,
    db: &mut WalletDatabase,
    ironwood_start: u64,
) -> Result<(), SyncError> {
    let roots = fetch_ironwood_subtree_roots(client.clone(), ironwood_start).await?;
    log::info!(
        "[{}] sync: downloaded {} ironwood subtree roots",
        elapsed(),
        roots.len()
    );
    if !roots.is_empty() {
        with_wallet_db_write_lock("sync_engine.put_ironwood_subtree_roots", || {
            db.put_ironwood_subtree_roots(ironwood_start, roots.as_slice())
                .map_err(|e| SyncError::db(format!("put_ironwood_subtree_roots: {e}")))
        })?;
    }
    Ok(())
}

/// Open a server-streaming `GetMempoolStream` RPC against
/// lightwalletd and return the tonic stream of raw transactions
/// sitting in the server's mempool.
///
/// The caller owns the reconnect loop. lightwalletd closes this
/// stream every time a new block is mined (the server-side
/// comment on `get_mempool_stream` explicitly says: "*close the
/// returned stream when a new block is mined*"), and the
/// [`crate::wallet::sync_engine::mempool`] observer relies on
/// that EOF to kick off its reconnect / re-decrypt cycle. Normal
/// termination therefore surfaces as `stream.message().await`
/// returning `Ok(None)`, not as an `Err` — the caller should not
/// treat that case as a failure.
///
/// The observer owns the start timeout. lightwalletd v0.6.1 and v0.6.3
/// can withhold response headers until they send the first mempool
/// transaction or end the stream at the next block. The observer gives
/// that wait three block spacings and counts timeouts as quiet retries.
///
/// This helper stays a thin wrapper on `client.get_mempool_stream`
/// so that error-to-`SyncError::Network` mapping lives in the
/// same place as every other lwd gRPC call.
pub(crate) async fn start_mempool_stream(
    client: &mut CompactTxStreamerClient<Channel>,
) -> Result<tonic::Streaming<RawTransaction>, SyncError> {
    client
        .get_mempool_stream(Request::new(Empty {}))
        .await
        .map(Response::into_inner)
        .map_err(|e| status_to_network_error("get_mempool_stream", e))
}

/// Streams compact blocks in `[start, end]` (inclusive) from
/// lightwalletd into an in-memory [`MemoryBlockSource`] that the scan
/// loop can hand straight to `scan_cached_blocks`. No file I/O — the
/// batch lives in RAM for exactly one scan call and is dropped
/// immediately after. Incomplete, oversized, or out-of-order responses are
/// rejected before the scanner can mistake them for progress.
///
/// Without `payloads`, the blocks leave out everyone's post-quantum payloads.
pub(super) async fn download_blocks(
    client: &mut CompactTxStreamerClient<Channel>,
    start: BlockHeight,
    end: BlockHeight,
    network: WalletNetwork,
    payloads: bool,
) -> Result<MemoryBlockSource, SyncError> {
    let start_height = u64::from(u32::from(start));
    let end_height = u64::from(u32::from(end));
    if network.is_nu_active(NetworkUpgrade::Nu9, end) {
        require_nu9_support(client).await?;
    }
    let mut stream = await_tonic_stream(
        "get_block_range",
        LIGHTWALLETD_STREAM_START_TIMEOUT,
        client.get_block_range(Request::new(BlockRange {
            start: Some(BlockId {
                height: start_height,
                hash: vec![],
            }),
            end: Some(BlockId {
                height: end_height,
                hash: vec![],
            }),
            pool_types: compact_block_pool_types(network, end, payloads),
        })),
    )
    .await
    .map_err(|e| status_to_network_error("get_block_range", e))?;

    // Each block is encoded as it arrives, so a queued batch never holds
    // more than one decoded block.
    let mut source =
        MemoryBlockSource::with_capacity(expected_block_count(start_height, end_height)?);
    for_each_compact_block(
        &mut stream,
        start_height,
        end_height,
        LIGHTWALLETD_STREAM_IDLE_TIMEOUT,
        None,
        Some(DownloadBudget::FOREGROUND),
        |block| {
            validate_scan_block(network, end, payloads, &block)?;
            source.push(block);
            Ok(())
        },
    )
    .await?;

    Ok(source)
}

async fn collect_compact_blocks_bounded<S>(
    stream: &mut S,
    start_height: u64,
    end_height: u64,
    idle_timeout: Duration,
    byte_limit: Option<usize>,
) -> Result<Vec<CompactBlock>, SyncError>
where
    S: Stream<Item = Result<CompactBlock, Status>> + Unpin,
{
    collect_compact_blocks_with_budget(
        stream,
        start_height,
        end_height,
        idle_timeout,
        byte_limit,
        None,
    )
    .await
}

async fn collect_compact_blocks_with_budget<S>(
    stream: &mut S,
    start_height: u64,
    end_height: u64,
    idle_timeout: Duration,
    byte_limit: Option<usize>,
    download_budget: Option<DownloadBudget>,
) -> Result<Vec<CompactBlock>, SyncError>
where
    S: Stream<Item = Result<CompactBlock, Status>> + Unpin,
{
    let mut blocks = Vec::new();
    blocks
        .try_reserve_exact(expected_block_count(start_height, end_height)?)
        .map_err(|_| SyncError::other("get_block_range request is too large"))?;
    for_each_compact_block(
        stream,
        start_height,
        end_height,
        idle_timeout,
        byte_limit,
        download_budget,
        |block| {
            blocks.push(block);
            Ok(())
        },
    )
    .await?;
    Ok(blocks)
}

/// Hands `keep` each block of the response for `start_height..=end_height`,
/// in order, rejecting a response with missing, extra, out-of-order or
/// (past `byte_limit`) oversized blocks.
async fn for_each_compact_block<S>(
    stream: &mut S,
    start_height: u64,
    end_height: u64,
    idle_timeout: Duration,
    byte_limit: Option<usize>,
    download_budget: Option<DownloadBudget>,
    mut keep: impl FnMut(CompactBlock) -> Result<(), SyncError>,
) -> Result<(), SyncError>
where
    S: Stream<Item = Result<CompactBlock, Status>> + Unpin,
{
    let expected_count = expected_block_count(start_height, end_height)?;
    let mut received = 0usize;
    let mut byte_count = 0usize;
    let mut network_wait = Duration::ZERO;
    loop {
        let read_message = await_stream_message("get_block_range stream", idle_timeout, async {
            match stream.next().await {
                Some(Ok(block)) => Ok(Some(block)),
                Some(Err(status)) => Err(status),
                None => Ok(None),
            }
        });
        let started_waiting = tokio::time::Instant::now();
        let next = if let Some(budget) = download_budget {
            let remaining = budget.allowance(byte_count).saturating_sub(network_wait);
            if remaining.is_zero() {
                return Err(slow_download_error());
            }
            tokio::time::timeout(remaining, read_message)
                .await
                .map_err(|_| slow_download_error())??
        } else {
            read_message.await?
        };
        // Only wait time in this network collector counts. The scanner and
        // wallet writer run after it returns and cannot consume its budget.
        network_wait = network_wait.saturating_add(started_waiting.elapsed());
        let Some(block) = next else {
            break;
        };

        if received >= expected_count {
            return Err(SyncError::net(format!(
                "get_block_range returned more than {expected_count} blocks for request \
                 {start_height}..={end_height}"
            )));
        }
        let offset = u64::try_from(received)
            .map_err(|_| SyncError::other("get_block_range response is too large"))?;
        let expected_height = start_height
            .checked_add(offset)
            .ok_or_else(|| SyncError::other("get_block_range response height overflowed"))?;
        if block.height != expected_height {
            return Err(SyncError::net(format!(
                "get_block_range returned height {} while expecting {expected_height} for \
                 request {start_height}..={end_height}",
                block.height,
            )));
        }
        byte_count += prost::Message::encoded_len(&block);
        if byte_limit.is_some_and(|limit| byte_count > limit) {
            return Err(SyncError::other("Gift Card range exceeds memory limit"));
        }
        keep(block)?;
        received += 1;
    }

    if received != expected_count {
        return Err(SyncError::net(format!(
            "get_block_range returned {received} of {expected_count} blocks for request \
             {start_height}..={end_height}",
        )));
    }

    Ok(())
}

fn expected_block_count(start_height: u64, end_height: u64) -> Result<usize, SyncError> {
    let count = end_height
        .checked_sub(start_height)
        .and_then(|distance| distance.checked_add(1))
        .ok_or_else(|| {
            SyncError::other(format!(
                "get_block_range request {start_height}..={end_height} is reversed or too large"
            ))
        })?;
    usize::try_from(count).map_err(|_| SyncError::other("get_block_range request is too large"))
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::sync::{
        atomic::{AtomicUsize, Ordering},
        Arc,
    };

    fn compact_block(height: u64) -> CompactBlock {
        CompactBlock {
            height,
            ..Default::default()
        }
    }

    #[tokio::test(flavor = "current_thread")]
    async fn a_single_threaded_runtime_opens_the_direct_connection_without_pings() {
        assert!(!keep_alive_fits_runtime());
    }

    #[tokio::test(flavor = "multi_thread", worker_threads = 2)]
    async fn a_multi_threaded_runtime_pings_the_direct_connection() {
        assert!(keep_alive_fits_runtime());
    }

    async fn collect_fake_blocks(
        start: u64,
        end: u64,
        heights: &[u64],
        seen: Arc<AtomicUsize>,
    ) -> Result<Vec<CompactBlock>, SyncError> {
        let mut stream = futures::stream::iter(
            heights
                .iter()
                .copied()
                .map(compact_block)
                .map(Ok::<_, Status>),
        )
        .inspect(move |_| {
            seen.fetch_add(1, Ordering::SeqCst);
        });
        collect_compact_blocks(&mut stream, start, end, Duration::from_secs(1)).await
    }

    #[test]
    fn compact_block_hash_response_must_match_the_request() {
        let requested_height = 100;
        let valid = CompactBlock {
            height: requested_height,
            hash: vec![0x11; 32],
            ..Default::default()
        };

        assert_eq!(
            validate_compact_block_hash(requested_height, &valid).unwrap(),
            BlockHash([0x11; 32]),
        );

        for (label, block) in [
            (
                "wrong height",
                CompactBlock {
                    height: requested_height + 1,
                    ..valid.clone()
                },
            ),
            (
                "missing hash",
                CompactBlock {
                    hash: vec![],
                    ..valid.clone()
                },
            ),
            (
                "short hash",
                CompactBlock {
                    hash: vec![0x11; 31],
                    ..valid.clone()
                },
            ),
            (
                "long hash",
                CompactBlock {
                    hash: vec![0x11; 33],
                    ..valid.clone()
                },
            ),
        ] {
            assert!(
                validate_compact_block_hash(requested_height, &block).is_err(),
                "{label} should fail validation",
            );
        }
    }

    #[test]
    fn onion_lightwalletd_hosts_enable_onion_service_connections() {
        for (url, expected) in [
            ("https://example.com", false),
            ("https://lightwalletd.example.onion", true),
            ("https://LIGHTWALLETD.EXAMPLE.ONION", true),
        ] {
            let endpoint = Endpoint::from_shared(url.to_string()).expect("valid endpoint");
            assert_eq!(endpoint_allows_onion_services(&endpoint), expected, "{url}");
        }
    }

    #[test]
    fn block_downloads_never_go_direct_to_an_onion_service() {
        for (url, expected) in [
            ("https://zec.rocks:443", true),
            ("https://lightwalletd.example.onion:443", false),
            ("https://LIGHTWALLETD.EXAMPLE.ONION:443", false),
            ("https://lightwalletd.example.onion.:443", false),
        ] {
            assert_eq!(block_download_can_go_direct(url), expected, "{url}");
        }
    }

    #[tokio::test]
    async fn the_block_download_opener_refuses_an_onion_service_before_dialing() {
        let error = open_block_download_lwd_transport("https://lightwalletd.example.onion:443")
            .await
            .expect_err("an onion service is reachable only over Tor");
        let message = error.to_string();
        assert!(
            !message.contains("gRPC connect failed"),
            "the opener dialed the onion service: {message}"
        );
    }

    #[tokio::test]
    async fn stalled_address_utxo_stream_start_is_bounded() {
        let result = tokio::time::timeout(
            Duration::from_secs(1),
            await_address_utxo_stream(
                Duration::from_millis(5),
                std::future::pending::<Result<Response<AddressUtxoStream>, Status>>(),
            ),
        )
        .await
        .expect("test guard: address UTXO stream start hung");

        assert!(matches!(
            result,
            Err(SyncError::Network(message))
                if message.contains("get_address_utxos_stream")
                    && message.contains("timed out")
        ));
    }

    #[tokio::test]
    async fn stalled_stream_message_is_bounded() {
        let result = tokio::time::timeout(
            Duration::from_secs(1),
            await_stream_message::<service::GetAddressUtxosReply, _>(
                "get_address_utxos_stream",
                Duration::from_millis(5),
                std::future::pending(),
            ),
        )
        .await
        .expect("test guard: address UTXO stream message hung");

        assert!(matches!(
            result,
            Err(SyncError::Network(message))
                if message.contains("get_address_utxos_stream")
                    && message.contains("timed out")
        ));
    }

    #[tokio::test]
    async fn background_transport_stays_direct_while_tor_is_desired() {
        // The background lane is pinned direct as a product decision: Tor
        // covers foreground traffic, and a background pass never brings Tor
        // up or borrows the foreground's client. Routed through the policy,
        // this call would be refused the moment Tor was desired; pinned, it
        // reaches the socket and fails only because nothing is listening.
        let _policy = crate::network_privacy::test_route_policy::lock_route_policy();
        crate::network_privacy::begin_tor_enable();

        let error = open_background_direct_lwd_channel("http://127.0.0.1:1")
            .await
            .expect_err("nothing listens on port 1");

        let message = error.to_string();
        assert!(
            message.contains("gRPC connect failed"),
            "expected a transport failure, got a policy refusal: {message}"
        );
    }

    #[tokio::test]
    async fn direct_connections_keep_tcp_nodelay_enabled() {
        // A direct-route lease aborts itself whenever the process-wide route is
        // Tor, so this has to hold the policy even though it never writes it.
        let _policy = crate::network_privacy::test_route_policy::lock_route_policy();
        let listener = tokio::net::TcpListener::bind((std::net::Ipv4Addr::LOCALHOST, 0))
            .await
            .expect("bind loopback listener");
        let port = listener.local_addr().expect("listener address").port();
        let accepted =
            tokio::spawn(async move { listener.accept().await.map(|(stream, _)| stream) });

        let uri: Uri = format!("http://127.0.0.1:{port}")
            .parse()
            .expect("valid loopback URI");
        let connection = DirectRouteConnector::new()
            .call(uri)
            .await
            .expect("direct loopback connection");

        assert!(connection
            .inner()
            .inner()
            .nodelay()
            .expect("read TCP_NODELAY"));
        accepted
            .await
            .expect("accept task")
            .expect("accepted connection");
    }

    #[test]
    fn devnet_requires_payload_coverage_only_from_the_activation_block() {
        let network = WalletNetwork::Test;
        let height = 4_795_153u32;
        crate::wallet::network::configure_testnet_nu9_activation_height(height).unwrap();
        let selector = service::PoolType::IronwoodOpaquePayloads as i32;
        assert!(!compact_block_pool_types(network, (height - 1).into(), true).contains(&selector));
        assert!(compact_block_pool_types(network, height.into(), true).contains(&selector));
        assert!(!compact_block_pool_types(network, height.into(), false).contains(&selector));
        let main = compact_block_pool_types(WalletNetwork::Main, height.into(), true);
        assert!(!main.contains(&selector));
        let mut block = CompactBlock {
            height: u64::from(height - 1),
            hash: vec![1; 32],
            prev_hash: vec![2; 32],
            ..Default::default()
        };
        validate_scan_block(network, block.height(), true, &block).unwrap();
        block.height += 1;
        assert!(validate_scan_block(network, block.height(), true, &block).is_err());
        validate_scan_block(network, block.height(), false, &block).unwrap();
        block.ironwood_opaque_payloads_included = true;
        validate_scan_block(network, block.height(), true, &block).unwrap();
        // A server that sends everyone's payloads unasked is refused.
        assert!(validate_scan_block(network, block.height(), false, &block).is_err());
    }

    #[cfg(feature = "bonsai-regtest")]
    #[test]
    fn regtest_requests_and_requires_hybrid_payloads_from_nu9() {
        use crate::wallet::network::*;
        let network = WalletNetwork::Regtest;
        configure_regtest_nu6_3_activation_height(110).unwrap();
        configure_regtest_nu7_activation_height(112).unwrap();
        configure_bonsai(114, 114).unwrap();
        let selector = service::PoolType::IronwoodOpaquePayloads as i32;
        let requests_payloads =
            |h: u32| compact_block_pool_types(network, h.into(), true).contains(&selector);
        assert!(!requests_payloads(120));
        assert!(configure_regtest_nu9_activation_height(114).is_err());
        configure_regtest_nu9_activation_height(120).unwrap();
        assert!(!requests_payloads(119));
        assert!(requests_payloads(120));
        assert!(configure_regtest_nu9_activation_height(121).is_err());
        let mut block = CompactBlock {
            height: 120,
            hash: vec![1; 32],
            prev_hash: vec![2; 32],
            ..Default::default()
        };
        assert!(validate_scan_block(network, block.height(), true, &block).is_err());
        block.ironwood_opaque_payloads_included = true;
        validate_scan_block(network, block.height(), true, &block).unwrap();
    }

    #[test]
    fn explicit_ironwood_pool_requests_follow_nu6_3_activation() {
        let all_shielded_pools = vec![
            service::PoolType::Sapling as i32,
            service::PoolType::Orchard as i32,
            service::PoolType::Ironwood as i32,
        ];

        for network in [WalletNetwork::Main, WalletNetwork::Test] {
            let activation = network
                .activation_height(NetworkUpgrade::Nu6_3)
                .expect("NU6.3 activation height");

            assert!(compact_block_pool_types(network, activation - 1, true).is_empty());
            assert_eq!(
                compact_block_pool_types(network, activation, true),
                all_shielded_pools,
            );
        }
    }

    #[tokio::test]
    async fn compact_block_stream_accepts_only_the_exact_requested_range() {
        for (name, start, end, heights, expected_seen, error_fragment) in [
            ("one block", 10, 10, vec![10], 1, None),
            ("ordered range", 10, 12, vec![10, 11, 12], 3, None),
            ("empty", 10, 10, vec![], 0, Some("returned 0 of 1")),
            ("short", 10, 12, vec![10, 11], 2, Some("returned 2 of 3")),
            (
                "extra",
                10,
                12,
                vec![10, 11, 12, 13, 14],
                4,
                Some("returned more than 3"),
            ),
            (
                "out of order",
                10,
                12,
                vec![10, 12, 11, 13],
                2,
                Some("height 12 while expecting 11"),
            ),
            (
                "duplicate",
                10,
                12,
                vec![10, 10, 11, 12],
                2,
                Some("height 10 while expecting 11"),
            ),
            (
                "starts late",
                10,
                12,
                vec![11, 12, 13],
                1,
                Some("height 11 while expecting 10"),
            ),
        ] {
            let seen = Arc::new(AtomicUsize::new(0));
            let result = collect_fake_blocks(start, end, &heights, seen.clone()).await;
            assert_eq!(seen.load(Ordering::SeqCst), expected_seen, "{name}");
            match error_fragment {
                Some(fragment) => {
                    let error = result.expect_err(name);
                    assert!(
                        matches!(error, SyncError::Network(ref message) if message.contains(fragment)),
                        "{name}: {error}"
                    );
                }
                None => {
                    let blocks = result.expect(name);
                    assert_eq!(
                        blocks.iter().map(|block| block.height).collect::<Vec<_>>(),
                        heights,
                        "{name}"
                    );
                }
            }
        }
    }

    #[tokio::test]
    async fn invalid_compact_block_requests_are_rejected_before_polling() {
        for (name, start, end) in [
            ("reversed", 12, 10),
            ("inclusive count overflow", 0, u64::MAX),
        ] {
            let seen = Arc::new(AtomicUsize::new(0));
            let error = collect_fake_blocks(start, end, &[10, 11], seen.clone())
                .await
                .expect_err(name);
            assert_eq!(seen.load(Ordering::SeqCst), 0, "{name}");
            assert!(matches!(error, SyncError::Other(_)), "{name}: {error}");
        }
    }

    #[tokio::test]
    async fn card_stream_stops_when_the_memory_budget_is_exceeded() {
        let mut stream = futures::stream::iter([Ok(compact_block(10)), Ok(compact_block(11))]);
        let limit = prost::Message::encoded_len(&compact_block(10));
        let error = collect_compact_blocks_bounded(
            &mut stream,
            10,
            11,
            Duration::from_secs(1),
            Some(limit),
        )
        .await
        .unwrap_err();
        assert!(error.to_string().contains("range exceeds memory limit"));
    }

    #[tokio::test(start_paused = true)]
    async fn foreground_compact_blocks_reject_a_trickle_that_never_hits_the_idle_timeout() {
        let stream = futures::stream::unfold(10u64, |height| async move {
            tokio::time::sleep(Duration::from_millis(20)).await;
            Some((Ok(compact_block(height)), height + 1))
        });
        let mut stream = Box::pin(stream);
        let started = tokio::time::Instant::now();
        let error = collect_compact_blocks_with_budget(
            &mut stream,
            10,
            109,
            Duration::from_millis(30),
            None,
            Some(DownloadBudget {
                grace: Duration::from_millis(60),
                min_bytes_per_second: 4096,
                ceiling: Duration::from_millis(200),
            }),
        )
        .await
        .unwrap_err();
        assert!(is_slow_endpoint_error(&error), "{error}");
        assert!(started.elapsed() < Duration::from_millis(70));
    }

    #[tokio::test(start_paused = true)]
    async fn foreground_download_budget_allows_larger_responsive_blocks_more_transfer_time() {
        let stream = futures::stream::unfold(10u64, |height| async move {
            match height {
                10 => {
                    tokio::time::sleep(Duration::from_millis(5)).await;
                    Some((
                        Ok(CompactBlock {
                            hash: vec![0; 64 * 1024],
                            ..compact_block(height)
                        }),
                        height + 1,
                    ))
                }
                11 => {
                    tokio::time::sleep(Duration::from_millis(60)).await;
                    Some((Ok(compact_block(height)), height + 1))
                }
                _ => None,
            }
        });
        let mut stream = Box::pin(stream);
        let blocks = collect_compact_blocks_with_budget(
            &mut stream,
            10,
            11,
            Duration::from_millis(100),
            None,
            Some(DownloadBudget {
                grace: Duration::from_millis(20),
                min_bytes_per_second: 4096,
                ceiling: Duration::from_millis(200),
            }),
        )
        .await
        .unwrap();
        assert_eq!(blocks.len(), 2);
    }

    #[tokio::test(start_paused = true)]
    async fn foreground_download_ceiling_bounds_a_stream_even_when_bytes_buy_more_time() {
        let stream = futures::stream::unfold(10u64, |height| async move {
            tokio::time::sleep(Duration::from_millis(10)).await;
            Some((
                Ok(CompactBlock {
                    hash: vec![0; 64 * 1024],
                    ..compact_block(height)
                }),
                height + 1,
            ))
        });
        let mut stream = Box::pin(stream);
        let started = tokio::time::Instant::now();
        let error = collect_compact_blocks_with_budget(
            &mut stream,
            10,
            109,
            Duration::from_millis(30),
            None,
            Some(DownloadBudget {
                grace: Duration::from_millis(20),
                min_bytes_per_second: 4096,
                ceiling: Duration::from_millis(50),
            }),
        )
        .await
        .unwrap_err();
        assert!(is_slow_endpoint_error(&error), "{error}");
        assert_eq!(started.elapsed(), Duration::from_millis(50));
    }

    #[test]
    fn only_sustained_slow_download_errors_bypass_same_endpoint_retries() {
        assert!(is_slow_endpoint_error(&slow_download_error()));
        assert!(!is_slow_endpoint_error(&SyncError::net(
            "get_block_range: unavailable"
        )));
        assert!(!is_slow_endpoint_error(&SyncError::other(
            SLOW_DOWNLOAD_PREFIX
        )));
    }

    #[tokio::test]
    async fn compact_block_stream_propagates_status_and_idle_timeout() {
        let mut failed_stream = futures::stream::iter([
            Ok(compact_block(10)),
            Err(Status::unavailable("test failure")),
        ]);
        let status_error =
            collect_compact_blocks(&mut failed_stream, 10, 11, Duration::from_secs(1))
                .await
                .expect_err("stream status must fail the batch");
        assert!(
            matches!(status_error, SyncError::Network(message) if message.contains("test failure"))
        );

        let mut stalled_stream = futures::stream::pending::<Result<CompactBlock, Status>>();
        let timeout_error =
            collect_compact_blocks(&mut stalled_stream, 10, 10, Duration::from_millis(5))
                .await
                .expect_err("idle stream must time out");
        assert!(
            matches!(timeout_error, SyncError::Network(message) if message.contains("timed out"))
        );
    }

    async fn sync_subtree_roots(
        client: &mut CompactTxStreamerClient<Channel>,
        db_path: &str,
        db: &mut WalletDatabase,
        network: WalletNetwork,
        tip: BlockHeight,
        fresh_circuit: bool,
    ) -> Result<(), SyncError> {
        if let Some(plan) = prepare_subtree_root_fetch(db_path, db, network, tip, fresh_circuit) {
            let fetched = fetch_subtree_roots(client.clone(), plan).await?;
            persist_subtree_roots(db, fetched)?;
        }
        Ok(())
    }

    const ROOTS_BIRTHDAY: u32 = 2_000_000;
    const ROOTS_SCAN_HEIGHT: u32 = ROOTS_BIRTHDAY + 200;
    const SHARD_SIZE: u32 = 1 << zcash_client_backend::data_api::ORCHARD_SHARD_HEIGHT;

    fn test_root_hash<H: incrementalmerkletree::Hashable>(index: u32) -> H {
        H::empty_root(incrementalmerkletree::Level::new(index as u8))
    }

    /// A wallet with one account and `counts` (Sapling, Orchard, Ironwood)
    /// downloaded subtree roots, the last completed after the birthday.
    fn wallet_with_roots(counts: (u32, u32, u32)) -> (tempfile::TempDir, WalletDatabase) {
        use incrementalmerkletree::Hashable;
        use orchard::tree::MerkleHashOrchard;
        use zcash_client_backend::data_api::WalletWrite;

        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("wallet.db").to_str().unwrap().to_string();
        let network = WalletNetwork::Main;
        let seed = crate::wallet::keys::mnemonic_to_seed(&crate::wallet::keys::generate_mnemonic())
            .unwrap();
        crate::wallet::keys::init_db_and_create_account(
            &path,
            network,
            &seed,
            Some(u64::from(ROOTS_BIRTHDAY)),
            "roots",
        )
        .unwrap();
        let mut db = crate::wallet::db::open_wallet_db_with_timeout(
            &path,
            network,
            crate::wallet::db::SYNC_DB_BUSY_TIMEOUT,
        )
        .unwrap();
        db.update_chain_tip(BlockHeight::from_u32(ROOTS_BIRTHDAY + 100))
            .unwrap();

        // Distinct hashes (stored root hashes are unique), completed every 10
        // blocks, the last one 5 blocks after the birthday.
        fn roots<H: Hashable>(count: u32) -> Vec<CommitmentTreeRoot<H>> {
            (0..count)
                .map(|i| {
                    let end = ROOTS_BIRTHDAY + 5 + 10 * i - 10 * (count - 1);
                    let hash = test_root_hash(i);
                    CommitmentTreeRoot::from_parts(BlockHeight::from_u32(end), hash)
                })
                .collect()
        }
        let (sapling, orchard, ironwood) = counts;
        db.put_sapling_subtree_roots(0, &roots::<sapling_crypto::Node>(sapling))
            .unwrap();
        db.put_orchard_subtree_roots(0, &roots::<MerkleHashOrchard>(orchard))
            .unwrap();
        db.put_ironwood_subtree_roots(0, &roots::<MerkleHashOrchard>(ironwood))
            .unwrap();
        (dir, db)
    }

    #[test]
    fn subtree_roots_stay_settled_only_while_no_new_root_can_exist() {
        const SHARD: u64 = 1 << 16;
        // Three rooted shards; the wallet is inside the fourth.
        let pool = |tree_size: u64, latest_root_end| PoolRoots {
            tree_size: tree_size as u32,
            rooted_shard_limit: 3,
            latest_root_end,
        };
        let settled =
            |max, full, tip, pools: &[PoolRoots]| subtree_roots_settled(max, full, tip, pools);
        let open = pool(3 * SHARD + 10, Some(800));
        assert!(settled(1_000, 1_000, 1_001, &[open, open, open]));
        assert!(settled(1_000, 1_000, 2_000, &[open]), "a 1,000-block gap");
        assert!(!settled(1_000, 1_000, 2_001, &[open]), "a longer gap");
        assert!(
            !settled(1_000, 900, 1_001, &[open]),
            "unscanned blocks below the tip"
        );
        // The fourth shard completed in scanned blocks without its root.
        assert!(!settled(
            1_000,
            1_000,
            1_001,
            &[open, pool(4 * SHARD, Some(800))]
        ));
        assert!(settled(
            1_000,
            1_000,
            1_001,
            &[pool(4 * SHARD - 1, Some(800))]
        ));
        // The newest root is within reorg reach of the scanned tip.
        assert!(!settled(1_000, 1_000, 1_001, &[pool(3 * SHARD, Some(901))]));
        assert!(settled(1_000, 1_000, 1_001, &[pool(3 * SHARD, Some(900))]));
        assert!(
            !settled(1_000, 1_000, 1_001, &[pool(10, None)]),
            "no root yet"
        );
    }

    #[test]
    fn a_wallet_without_scanned_blocks_downloads_its_roots() {
        let (dir, db) = wallet_with_roots((5, 3, 4));
        let path = dir.path().join("wallet.db");
        assert!(!stored_subtree_roots_settled(
            path.to_str().unwrap(),
            &db,
            WalletNetwork::Main,
            BlockHeight::from_u32(3_600_000),
        )
        .unwrap());
    }

    fn store_scanned_tip(conn: &Connection, height: u32, orchard_tree_size: u32) {
        conn.execute(
            "INSERT INTO blocks (
                height, hash, time, sapling_tree,
                sapling_commitment_tree_size, orchard_commitment_tree_size
             ) VALUES (?1, zeroblob(32), 0, X'', ?2, ?3)",
            rusqlite::params![height, 3 * SHARD_SIZE, orchard_tree_size],
        )
        .unwrap();
        conn.execute("DELETE FROM scan_queue", []).unwrap();
        conn.execute(
            "INSERT INTO scan_queue (block_range_start, block_range_end, priority)
             VALUES (?1, ?2, 10)",
            [ROOTS_BIRTHDAY, height + 1],
        )
        .unwrap();
    }

    fn orchard_subtree_end(conn: &Connection, index: u32) -> Option<u32> {
        conn.query_row(
            "SELECT subtree_end_height FROM orchard_tree_shards WHERE shard_index = ?1",
            [index],
            |row| row.get(0),
        )
        .unwrap()
    }

    async fn orchard_root_server(
        end_heights: Vec<u32>,
    ) -> (
        CompactTxStreamerClient<Channel>,
        Arc<std::sync::Mutex<Vec<GetSubtreeRootsArg>>>,
    ) {
        orchard_root_server_with_barrier(end_heights, None).await
    }

    async fn orchard_root_server_with_barrier(
        end_heights: Vec<u32>,
        response_barrier: Option<Arc<tokio::sync::Barrier>>,
    ) -> (
        CompactTxStreamerClient<Channel>,
        Arc<std::sync::Mutex<Vec<GetSubtreeRootsArg>>>,
    ) {
        use crate::wallet::sync_engine::test_lwd::grpc_frame;
        use bytes::Bytes;
        use http_body_util::{BodyExt, Full};
        use hyper_util::rt::{TokioExecutor, TokioIo};
        use prost::Message;
        use service::SubtreeRoot;

        struct Connector(Option<tokio::io::DuplexStream>);
        impl Service<Uri> for Connector {
            type Response = TokioIo<tokio::io::DuplexStream>;
            type Error = std::io::Error;
            type Future = std::future::Ready<Result<Self::Response, Self::Error>>;

            fn poll_ready(
                &mut self,
                _: &mut std::task::Context<'_>,
            ) -> std::task::Poll<Result<(), Self::Error>> {
                std::task::Poll::Ready(Ok(()))
            }

            fn call(&mut self, _: Uri) -> Self::Future {
                std::future::ready(Ok(TokioIo::new(self.0.take().unwrap())))
            }
        }

        let (client, server) = tokio::io::duplex(8192);
        let requests = Arc::new(std::sync::Mutex::new(Vec::new()));
        let recorded = requests.clone();
        let end_heights = Arc::new(end_heights);
        let service =
            hyper::service::service_fn(move |request: hyper::Request<hyper::body::Incoming>| {
                let recorded = recorded.clone();
                let end_heights = end_heights.clone();
                let response_barrier = response_barrier.clone();
                async move {
                    assert!(request.uri().path().ends_with("/GetSubtreeRoots"));
                    let body = request.into_body().collect().await.unwrap().to_bytes();
                    let args = GetSubtreeRootsArg::decode(&body[5..]).unwrap();
                    recorded.lock().unwrap().push(args);
                    if let Some(barrier) = response_barrier {
                        barrier.wait().await;
                    }
                    let mut response = Vec::new();
                    if args.shielded_protocol == i32::from(service::ShieldedProtocol::Orchard) {
                        for (index, &height) in end_heights
                            .iter()
                            .enumerate()
                            .skip(args.start_index as usize)
                        {
                            let root_hash =
                                test_root_hash::<orchard::tree::MerkleHashOrchard>(index as u32);
                            let root = SubtreeRoot {
                                root_hash: root_hash.to_bytes().to_vec(),
                                completing_block_height: u64::from(height),
                                ..Default::default()
                            };
                            response.extend_from_slice(&grpc_frame(&root));
                        }
                    }
                    Ok::<_, std::convert::Infallible>(
                        hyper::Response::builder()
                            .header("content-type", "application/grpc")
                            .header("grpc-status", "0")
                            .body(Full::new(Bytes::from(response)))
                            .unwrap(),
                    )
                }
            });
        tokio::spawn(async move {
            hyper::server::conn::http2::Builder::new(TokioExecutor::new())
                .serve_connection(TokioIo::new(server), service)
                .await
                .unwrap();
        });
        let channel = Endpoint::from_static("http://lightwalletd.test")
            .connect_with_connector(Connector(Some(client)))
            .await
            .unwrap();
        (CompactTxStreamerClient::new(channel), requests)
    }

    #[tokio::test]
    async fn subtree_root_streams_run_concurrently_for_every_active_pool() {
        for ironwood_active in [false, true] {
            let pool_count = if ironwood_active { 3 } else { 2 };
            // No response is released until every pool's request has arrived.
            // A sequential fetch would deadlock at the first request.
            let (client, requests) = orchard_root_server_with_barrier(
                Vec::new(),
                Some(Arc::new(tokio::sync::Barrier::new(pool_count))),
            )
            .await;
            let plan = SubtreeRootFetchPlan {
                sap_start: 1,
                orch_start: 2,
                ironwood_start: ironwood_active.then_some(3),
            };
            let fetched =
                tokio::time::timeout(Duration::from_secs(5), fetch_subtree_roots(client, plan))
                    .await
                    .expect("all active pool streams must start concurrently")
                    .unwrap();
            assert_eq!(fetched.ironwood.is_some(), ironwood_active);
            let mut actual: Vec<_> = requests
                .lock()
                .unwrap()
                .iter()
                .map(|req| (req.shielded_protocol, req.start_index))
                .collect();
            actual.sort_unstable();
            let mut expected = vec![
                (i32::from(service::ShieldedProtocol::Sapling), 1),
                (i32::from(service::ShieldedProtocol::Orchard), 2),
            ];
            if ironwood_active {
                expected.push((i32::from(service::ShieldedProtocol::Ironwood), 3));
            }
            expected.sort_unstable();
            assert_eq!(actual, expected);
        }
    }

    #[tokio::test]
    async fn settled_subtree_roots_are_still_downloaded_on_retry() {
        let (dir, mut db) = wallet_with_roots((3, 3, 0));
        let path = dir.path().join("wallet.db");
        let conn = Connection::open(&path).unwrap();
        let path = path.to_str().unwrap();
        let network = WalletNetwork::Main;
        let tip = BlockHeight::from_u32(ROOTS_SCAN_HEIGHT + 1);
        store_scanned_tip(&conn, ROOTS_SCAN_HEIGHT, 3 * SHARD_SIZE + 1);
        assert!(prepare_subtree_root_fetch(path, &db, network, tip, false).is_none());

        let (mut client, requests) = orchard_root_server(Vec::new()).await;
        sync_subtree_roots(&mut client, path, &mut db, network, tip, true)
            .await
            .unwrap();
        assert_eq!(requests.lock().unwrap().len(), 2);
    }

    #[tokio::test]
    async fn first_sync_after_shard_completion_downloads_its_root() {
        let (dir, mut db) = wallet_with_roots((3, 3, 0));
        let path = dir.path().join("wallet.db");
        let conn = Connection::open(&path).unwrap();
        let path = path.to_str().unwrap();
        let network = WalletNetwork::Main;
        let completed_at = ROOTS_SCAN_HEIGHT + 1;
        let tip = BlockHeight::from_u32(completed_at + 1);
        let (mut client, requests) = orchard_root_server(vec![
            ROOTS_BIRTHDAY - 15,
            ROOTS_BIRTHDAY - 5,
            ROOTS_BIRTHDAY + 5,
            completed_at,
        ])
        .await;
        conn.execute(
            "INSERT INTO orchard_tree_shards (shard_index, shard_data)
             SELECT 3, shard_data FROM orchard_tree_shards WHERE shard_index = 2",
            [],
        )
        .unwrap();
        store_scanned_tip(&conn, ROOTS_SCAN_HEIGHT, 4 * SHARD_SIZE - 1);
        sync_subtree_roots(
            &mut client,
            path,
            &mut db,
            network,
            completed_at.into(),
            false,
        )
        .await
        .unwrap();
        assert!(requests.lock().unwrap().is_empty());

        store_scanned_tip(&conn, completed_at, 4 * SHARD_SIZE);
        assert_eq!(orchard_subtree_end(&conn, 3), None);
        sync_subtree_roots(&mut client, path, &mut db, network, tip, false)
            .await
            .unwrap();
        assert_eq!(
            requests
                .lock()
                .unwrap()
                .iter()
                .find(|req| req.shielded_protocol == i32::from(service::ShieldedProtocol::Orchard))
                .unwrap()
                .start_index,
            2
        );
        assert_eq!(orchard_subtree_end(&conn, 3), Some(completed_at));
    }

    #[tokio::test]
    async fn sync_backfills_all_missing_roots_before_the_overlap() {
        for later_root_downloaded in [false, true] {
            let (dir, mut db) = wallet_with_roots((3, 6, 0));
            let path = dir.path().join("wallet.db");
            let conn = Connection::open(&path).unwrap();
            let path = path.to_str().unwrap();
            // Rows written by scanning have no completion height. A previous
            // download using the old cursor could also have rooted a later row.
            conn.execute(
                "UPDATE orchard_tree_shards SET subtree_end_height = NULL
                 WHERE shard_index BETWEEN 3 AND ?1",
                [if later_root_downloaded { 4 } else { 5 }],
            )
            .unwrap();
            let completed_shards = if later_root_downloaded { 6 } else { 5 };
            let end_heights: Vec<_> = (0..completed_shards)
                .map(|i| ROOTS_BIRTHDAY - 45 + 10 * i)
                .collect();
            let (mut client, requests) = orchard_root_server(end_heights.clone()).await;
            store_scanned_tip(&conn, ROOTS_SCAN_HEIGHT, completed_shards * SHARD_SIZE + 1);
            sync_subtree_roots(
                &mut client,
                path,
                &mut db,
                WalletNetwork::Main,
                (ROOTS_SCAN_HEIGHT + 1).into(),
                false,
            )
            .await
            .unwrap();
            assert_eq!(
                requests
                    .lock()
                    .unwrap()
                    .iter()
                    .find(|req| req.shielded_protocol
                        == i32::from(service::ShieldedProtocol::Orchard))
                    .unwrap()
                    .start_index,
                3
            );
            for index in 3..=4 {
                assert_eq!(
                    orchard_subtree_end(&conn, index),
                    Some(end_heights[index as usize])
                );
            }
            assert_eq!(orchard_subtree_end(&conn, 5), end_heights.get(5).copied());
        }
    }

    #[tokio::test]
    async fn a_failed_skip_check_still_downloads_roots() {
        let (dir, mut db) = wallet_with_roots((3, 3, 0));
        let path = dir.path().join("wallet.db");
        let conn = Connection::open(&path).unwrap();
        let path = path.to_str().unwrap();
        let network = WalletNetwork::Main;
        let tip = BlockHeight::from_u32(ROOTS_SCAN_HEIGHT + 1);
        store_scanned_tip(&conn, ROOTS_SCAN_HEIGHT, 3 * SHARD_SIZE + 1);
        assert!(stored_subtree_roots_settled(path, &db, network, tip).unwrap());

        let (mut client, requests) = orchard_root_server(Vec::new()).await;
        let missing_path = dir.path().join("missing.db");
        for (read_path, start_index) in [(missing_path.to_str().unwrap(), 0), (path, 1)] {
            if read_path == path {
                conn.execute("UPDATE blocks SET hash = zeroblob(31)", [])
                    .unwrap();
            }
            assert!(stored_subtree_roots_settled(read_path, &db, network, tip).is_err());
            sync_subtree_roots(&mut client, read_path, &mut db, network, tip, false)
                .await
                .unwrap();
            let starts: Vec<_> = requests
                .lock()
                .unwrap()
                .drain(..)
                .map(|req| req.start_index)
                .collect();
            assert_eq!(starts, [start_index, start_index]);
        }
    }

    #[test]
    fn next_subtree_indices_match_the_wallet_summary() {
        use zcash_client_backend::data_api::WalletRead;

        for (counts, expected) in [
            ((0, 0, 0), (0, 0, 0)),
            ((1, 1, 1), (0, 0, 0)),
            ((2, 1, 0), (0, 0, 0)),
            ((5, 3, 4), (3, 1, 2)),
        ] {
            let (dir, db) = wallet_with_roots(counts);
            let path = dir.path().join("wallet.db");
            let path = path.to_str().unwrap();
            let summary = db
                .get_wallet_summary(crate::wallet::confirmations_policy())
                .unwrap();
            // Without roots there is no progress estimate and so no summary;
            // downloads then started from 0.
            assert_eq!(summary.is_some(), counts != (0, 0, 0), "{counts:?}");
            assert_eq!(
                summary.map_or((0, 0, 0), |s| (
                    s.next_sapling_subtree_index(),
                    s.next_orchard_subtree_index(),
                    s.next_ironwood_subtree_index(),
                )),
                expected,
                "summary for {counts:?}",
            );
            assert_eq!(
                next_subtree_indices(path, true).unwrap(),
                expected,
                "{counts:?}"
            );
            // Before Ironwood activation its tree is not read.
            assert_eq!(
                next_subtree_indices(path, false).unwrap(),
                (expected.0, expected.1, 0),
                "{counts:?}",
            );
        }
    }
}

/// Nullifier-only compact blocks for Gift Card observation. The caller probes
/// Ironwood content against a full block before accepting this endpoint.
#[allow(deprecated)]
pub(super) async fn download_nullifiers(
    client: &mut CompactTxStreamerClient<Channel>,
    start: u32,
    end: u32,
    nu9: bool,
) -> Result<Vec<CompactBlock>, SyncError> {
    if nu9 {
        require_nu9_support(client).await?;
    }
    let mut stream = await_tonic_stream(
        "get_block_range_nullifiers",
        LIGHTWALLETD_STREAM_START_TIMEOUT,
        client.get_block_range_nullifiers(Request::new(BlockRange {
            start: Some(BlockId {
                height: start as u64,
                hash: vec![],
            }),
            end: Some(BlockId {
                height: end as u64,
                hash: vec![],
            }),
            pool_types: vec![service::PoolType::Ironwood as i32],
        })),
    )
    .await
    .map_err(|e| status_to_network_error("get_block_range_nullifiers", e))?;
    let blocks = collect_compact_blocks_bounded(
        &mut stream,
        start as u64,
        end as u64,
        LIGHTWALLETD_STREAM_IDLE_TIMEOUT,
        Some(16 * 1024 * 1024),
    )
    .await?;
    for block in &blocks {
        zcash_client_backend::sync::validate_ironwood_projection(
            block,
            IronwoodProjection::NullifiersOnly,
        )
        .map_err(|e| SyncError::parse(format!("Invalid Ironwood response: {e}")))?;
    }
    Ok(blocks)
}

#[cfg(test)]
async fn collect_compact_blocks<S>(
    stream: &mut S,
    start: u64,
    end: u64,
    idle: Duration,
) -> Result<Vec<CompactBlock>, SyncError>
where
    S: Stream<Item = Result<CompactBlock, Status>> + Unpin,
{
    collect_compact_blocks_bounded(stream, start, end, idle, None).await
}

pub(super) async fn download_card_blocks(
    client: &mut CompactTxStreamerClient<Channel>,
    start: u32,
    end: u32,
    nu9: bool,
) -> Result<Vec<CompactBlock>, SyncError> {
    if nu9 {
        require_nu9_support(client).await?;
    }
    let mut stream = await_tonic_stream(
        "gift_card_block_range",
        LIGHTWALLETD_STREAM_START_TIMEOUT,
        client.get_block_range(Request::new(BlockRange {
            start: Some(BlockId {
                height: start as u64,
                hash: vec![],
            }),
            end: Some(BlockId {
                height: end as u64,
                hash: vec![],
            }),
            pool_types: vec![service::PoolType::Ironwood as i32],
        })),
    )
    .await
    .map_err(|e| status_to_network_error("gift_card_block_range", e))?;
    let blocks = collect_compact_blocks_bounded(
        &mut stream,
        start as u64,
        end as u64,
        LIGHTWALLETD_STREAM_IDLE_TIMEOUT,
        Some(16 * 1024 * 1024),
    )
    .await?;
    for block in &blocks {
        zcash_client_backend::sync::validate_ironwood_projection(
            block,
            IronwoodProjection::Compact,
        )
        .map_err(|e| SyncError::parse(format!("Invalid Ironwood response: {e}")))?;
    }
    Ok(blocks)
}
