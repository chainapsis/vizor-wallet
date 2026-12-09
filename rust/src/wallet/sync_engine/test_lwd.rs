//! A request-recording lightwalletd for privacy-boundary tests.

use std::sync::{
    atomic::{AtomicBool, Ordering},
    Arc, Mutex,
};

use bytes::Bytes;
use http_body_util::{BodyExt, Full};
use hyper::service::service_fn;
use prost::Message;
use tonic::transport::Channel;
use zcash_client_backend::data_api::transparent_ledger::{
    TransparentLedgerMode, TransparentLedgerWrite,
};
use zcash_client_backend::proto::compact_formats::CompactBlock;
use zcash_client_backend::proto::service::{
    compact_tx_streamer_client::CompactTxStreamerClient, BlockId, BlockRange, LightdInfo,
    RawTransaction, SendResponse, TxFilter,
};

use crate::wallet::{db::open_wallet_db_with_timeout, network::WalletNetwork};

use super::SYNC_DB_BUSY_TIMEOUT;

type OnRequest = Arc<dyn Fn(&str) + Send + Sync>;

/// Transactions `GetTransaction` answers, by txid: raw bytes and height.
type Served = Arc<std::collections::HashMap<[u8; 32], (Vec<u8>, u64)>>;

/// Compact blocks `GetBlock` / `GetBlockRange` serve in compact-PQ tests.
type CompactBlocks = Arc<Mutex<std::collections::BTreeMap<u64, CompactBlock>>>;

/// Recorded `GetBlockRange` requests: `(start_height, end_height, pool_types)`.
type RangeRequests = Arc<Mutex<Vec<(u64, u64, Vec<i32>)>>>;

/// Records every request path. Address history returns `history_tx`, or ends
/// with no transaction when `history_tx` is empty;
/// transaction lookups answer "not found" unless the transaction is served,
/// `GetLatestBlock` reports
/// `tip_height` (with a zero hash unless started with
/// [`Self::start_at_tip`]), and UTXO streams are empty.
pub(crate) struct CapturingLwd {
    pub(crate) client: CompactTxStreamerClient<Channel>,
    /// The transport `client` uses, for calls that layer services over it.
    pub(crate) channel: Channel,
    pub(crate) url: String,
    requests: Arc<Mutex<Vec<(String, std::net::SocketAddr)>>>,
    range_requests: RangeRequests,
    utxos: Arc<Mutex<zcash_client_backend::proto::service::GetAddressUtxosReplyList>>,
    response_gates: Arc<Mutex<std::collections::HashMap<&'static str, Arc<tokio::sync::Notify>>>>,
    server: tokio::task::JoinHandle<()>,
}

impl CapturingLwd {
    /// Holds each response to `rpc` asynchronously until its gate is released.
    pub(crate) fn hold_responses(&self, rpc: &'static str) -> Arc<tokio::sync::Notify> {
        let gate = Arc::new(tokio::sync::Notify::new());
        self.response_gates
            .lock()
            .unwrap()
            .insert(rpc, gate.clone());
        gate
    }

    pub(crate) async fn start(history_tx: Vec<u8>) -> Self {
        Self::start_with(history_tx, 0, |_| {}).await
    }

    /// Like [`Self::start`], but runs `on_request` with each request path after
    /// recording it and before answering, so a test can act at the moment a
    /// request is dispatched.
    pub(crate) async fn start_with(
        history_tx: Vec<u8>,
        tip_height: u64,
        on_request: impl Fn(&str) + Send + Sync + 'static,
    ) -> Self {
        Self::start_inner(
            history_tx,
            tip_height,
            on_request,
            false,
            None,
            Served::default(),
            vec![0; 32],
        )
        .await
    }

    /// Like [`Self::start_with`], but `GetTransaction` answers each of
    /// `served` (txid, raw bytes, height) with the transaction.
    pub(crate) async fn start_serving(
        served: Vec<([u8; 32], Vec<u8>, u64)>,
        tip_height: u64,
        on_request: impl Fn(&str) + Send + Sync + 'static,
    ) -> Self {
        let served = served
            .into_iter()
            .map(|(txid, bytes, height)| (txid, (bytes, height)))
            .collect();
        Self::start_inner(
            Vec::new(),
            tip_height,
            on_request,
            false,
            None,
            Arc::new(served),
            vec![0; 32],
        )
        .await
    }

    /// A real successful broadcast response for durable operation recovery tests.
    pub(crate) async fn start_for_broadcast(tip_height: u64) -> Self {
        Self::start_inner(
            Vec::new(),
            tip_height,
            |_| {},
            true,
            None,
            Served::default(),
            vec![0; 32],
        )
        .await
    }

    /// Like [`Self::start_for_broadcast`], but every `SendTransaction`
    /// response waits for a permit on the returned gate after the request
    /// has been received in full.
    pub(crate) async fn start_for_held_broadcast(
        tip_height: u64,
    ) -> (Self, Arc<tokio::sync::Notify>) {
        let gate = Arc::new(tokio::sync::Notify::new());
        let lwd = Self::start_inner(
            Vec::new(),
            tip_height,
            |_| {},
            true,
            Some(gate.clone()),
            Served::default(),
            vec![0; 32],
        )
        .await;
        (lwd, gate)
    }

    /// Like [`Self::start`], but `GetLatestBlock` reports a tip at
    /// `tip_height` with `tip_hash` (internal byte order), so a wallet scanned
    /// through that block sees no reorg and a whole sync can complete.
    pub(crate) async fn start_at_tip(tip_height: u64, tip_hash: [u8; 32]) -> Self {
        Self::start_inner(
            Vec::new(),
            tip_height,
            |_| {},
            false,
            None,
            Served::default(),
            tip_hash.to_vec(),
        )
        .await
    }

    #[allow(clippy::too_many_arguments)]
    async fn start_inner(
        history_tx: Vec<u8>,
        tip_height: u64,
        on_request: impl Fn(&str) + Send + Sync + 'static,
        accept_broadcast: bool,
        send_gate: Option<Arc<tokio::sync::Notify>>,
        served: Served,
        tip_hash: Vec<u8>,
    ) -> Self {
        Self::start_inner_config(
            history_tx,
            tip_height,
            on_request,
            accept_broadcast,
            send_gate,
            served,
            tip_hash,
            false,
        )
        .await
    }

    pub(crate) async fn start_for_bonsai(tip_height: u64) -> Self {
        Self::start_for_bonsai_at_tip(tip_height, [0; 32]).await
    }

    pub(crate) async fn start_for_bonsai_at_tip(tip_height: u64, tip_hash: [u8; 32]) -> Self {
        Self::start_inner_config(
            Vec::new(),
            tip_height,
            |_| {},
            true,
            None,
            Served::default(),
            tip_hash.to_vec(),
            true,
        )
        .await
    }

    /// Like [`Self::start_for_bonsai`], but runs `on_request` with each request
    /// path before answering, as [`Self::start_with`] does.
    pub(crate) async fn start_for_bonsai_with(
        tip_height: u64,
        on_request: impl Fn(&str) + Send + Sync + 'static,
    ) -> Self {
        Self::start_inner_config(
            Vec::new(),
            tip_height,
            on_request,
            true,
            None,
            Served::default(),
            vec![0; 32],
            true,
        )
        .await
    }

    pub(crate) async fn start_for_bonsai_rejecting_at_tip(
        tip_height: u64,
        tip_hash: [u8; 32],
    ) -> Self {
        Self::start_inner_config(
            Vec::new(),
            tip_height,
            |_| {},
            false,
            None,
            Served::default(),
            tip_hash.to_vec(),
            true,
        )
        .await
    }

    pub(crate) async fn start_for_bonsai_serving(
        tip_height: u64,
        served: Vec<([u8; 32], Vec<u8>, u64)>,
    ) -> Self {
        let served = Arc::new(
            served
                .into_iter()
                .map(|(id, raw, h)| (id, (raw, h)))
                .collect(),
        );
        Self::start_inner_config(
            vec![],
            tip_height,
            |_| {},
            true,
            None,
            served,
            vec![0; 32],
            true,
        )
        .await
    }

    /// Serves `blocks` on `GetBlock` and `GetBlockRange` with explicit `pq_compact_support`
    /// and `pq_transparent_support` capability bits for zero-disclosure compact PQ sync tests.
    pub(crate) async fn start_for_bonsai_compact(
        tip_height: u64,
        tip_hash: [u8; 32],
        blocks: std::collections::BTreeMap<u64, CompactBlock>,
        pq_compact_support: bool,
        pq_transparent_support: bool,
    ) -> Self {
        Self::start_inner_full(
            Vec::new(),
            tip_height,
            |_| {},
            true,
            None,
            Served::default(),
            tip_hash.to_vec(),
            true,
            pq_transparent_support,
            pq_compact_support,
            Arc::new(Mutex::new(blocks)),
        )
        .await
    }

    #[allow(clippy::too_many_arguments)]
    async fn start_inner_config(
        history_tx: Vec<u8>,
        tip_height: u64,
        on_request: impl Fn(&str) + Send + Sync + 'static,
        accept_broadcast: bool,
        send_gate: Option<Arc<tokio::sync::Notify>>,
        served: Served,
        tip_hash: Vec<u8>,
        pq: bool,
    ) -> Self {
        Self::start_inner_full(
            history_tx,
            tip_height,
            on_request,
            accept_broadcast,
            send_gate,
            served,
            tip_hash,
            pq,
            pq,
            false,
            Arc::new(Mutex::new(std::collections::BTreeMap::new())),
        )
        .await
    }

    #[allow(clippy::too_many_arguments)]
    async fn start_inner_full(
        history_tx: Vec<u8>,
        tip_height: u64,
        on_request: impl Fn(&str) + Send + Sync + 'static,
        accept_broadcast: bool,
        send_gate: Option<Arc<tokio::sync::Notify>>,
        served: Served,
        tip_hash: Vec<u8>,
        pq: bool,
        pq_transparent_support: bool,
        pq_compact_support: bool,
        compact_blocks: CompactBlocks,
    ) -> Self {
        let requests = Arc::new(Mutex::new(Vec::new()));
        let range_requests: RangeRequests = Arc::new(Mutex::new(Vec::new()));
        let recorded_ranges = range_requests.clone();
        let served_blocks = compact_blocks.clone();
        let utxos = Arc::new(Mutex::new(
            zcash_client_backend::proto::service::GetAddressUtxosReplyList::default(),
        ));
        let served_utxos = utxos.clone();
        let response_gates = Arc::new(Mutex::new(std::collections::HashMap::<
            &'static str,
            Arc<tokio::sync::Notify>,
        >::new()));
        let server_gates = response_gates.clone();
        let recorded = requests.clone();
        let on_request: OnRequest = Arc::new(on_request);
        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let endpoint = listener.local_addr().unwrap();
        let server = tokio::spawn(async move {
            loop {
                let (stream, peer) = listener.accept().await.unwrap();
                let recorded = recorded.clone();
                let recorded_ranges = recorded_ranges.clone();
                let served_blocks = served_blocks.clone();
                let utxos = served_utxos.clone();
                let response_gates = server_gates.clone();
                let on_request = on_request.clone();
                let history_tx = history_tx.clone();
                let send_gate = send_gate.clone();
                let served = served.clone();
                let tip_hash = tip_hash.clone();
                tokio::spawn(async move {
                    let service =
                        service_fn(move |request: hyper::Request<hyper::body::Incoming>| {
                            let path = request.uri().path().to_owned();
                            recorded.lock().unwrap().push((path.clone(), peer));
                            on_request(&path);
                            let response_gate = response_gates
                                .lock()
                                .unwrap()
                                .iter()
                                .find(|(rpc, _)| path.ends_with(**rpc))
                                .map(|(_, gate)| gate.clone());
                            let history_tx = history_tx.clone();
                            let recorded_ranges = recorded_ranges.clone();
                            let served_blocks = served_blocks.clone();
                            let utxos = utxos.clone();
                            let send_gate = send_gate.clone();
                            let served = served.clone();
                            let tip_hash = tip_hash.clone();
                            async move {
                                if let Some(gate) = response_gate {
                                    gate.notified().await;
                                }
                                if path.ends_with("/GetBlockRange")
                                    && !served_blocks.lock().unwrap().is_empty()
                                {
                                    let body = request.into_body().collect().await;
                                    let range = body.ok().and_then(|body| {
                                        let bytes = body.to_bytes();
                                        BlockRange::decode(bytes.get(5..)?).ok()
                                    });
                                    let grpc = hyper::Response::builder()
                                        .header("content-type", "application/grpc");
                                    let Some(range) = range else {
                                        return Ok::<_, std::convert::Infallible>(
                                            grpc.header("grpc-status", "3")
                                                .body(Full::new(Bytes::new()))
                                                .unwrap(),
                                        );
                                    };
                                    let start = range.start.map_or(0, |b| b.height);
                                    let end = range.end.map_or(0, |b| b.height);
                                    recorded_ranges.lock().unwrap().push((
                                        start,
                                        end,
                                        range.pool_types.clone(),
                                    ));
                                    let blocks = served_blocks.lock().unwrap();
                                    let mut frames = Vec::new();
                                    for h in start..=end {
                                        match blocks.get(&h) {
                                            Some(block) => {
                                                frames.extend_from_slice(&grpc_frame(block))
                                            }
                                            None => {
                                                return Ok::<_, std::convert::Infallible>(
                                                    grpc.header("grpc-status", "11")
                                                        .header("grpc-message", "missing block")
                                                        .body(Full::new(Bytes::new()))
                                                        .unwrap(),
                                                );
                                            }
                                        }
                                    }
                                    return Ok::<_, std::convert::Infallible>(
                                        grpc.header("grpc-status", "0")
                                            .body(Full::new(Bytes::from(frames)))
                                            .unwrap(),
                                    );
                                }
                                if path.ends_with("/GetBlock")
                                    && !served_blocks.lock().unwrap().is_empty()
                                {
                                    let body = request.into_body().collect().await;
                                    let req = body.ok().and_then(|body| {
                                        let bytes = body.to_bytes();
                                        BlockId::decode(bytes.get(5..)?).ok()
                                    });
                                    let grpc = hyper::Response::builder()
                                        .header("content-type", "application/grpc");
                                    let found = req.and_then(|b| {
                                        served_blocks.lock().unwrap().get(&b.height).cloned()
                                    });
                                    let response = match found {
                                        Some(block) => grpc
                                            .header("grpc-status", "0")
                                            .body(Full::new(grpc_frame(&block))),
                                        None => grpc
                                            .header("grpc-status", "11")
                                            .header("grpc-message", "not found")
                                            .body(Full::new(Bytes::new())),
                                    };
                                    return Ok::<_, std::convert::Infallible>(response.unwrap());
                                }
                                if path.ends_with("/GetTransaction") && !served.is_empty() {
                                    let body = request.into_body().collect().await;
                                    let filter = body.ok().and_then(|body| {
                                        let bytes = body.to_bytes();
                                        TxFilter::decode(bytes.get(5..)?).ok()
                                    });
                                    let found = filter.and_then(|filter| {
                                        served.get(filter.hash.as_slice()).cloned()
                                    });
                                    let grpc = hyper::Response::builder()
                                        .header("content-type", "application/grpc");
                                    let response = match found {
                                        Some((data, height)) => {
                                            grpc.header("grpc-status", "0").body(Full::new(
                                                grpc_frame(&RawTransaction { data, height }),
                                            ))
                                        }
                                        None => grpc
                                            .header("grpc-status", "5")
                                            .header("grpc-message", "not found")
                                            .body(Full::new(Bytes::new())),
                                    };
                                    return Ok::<_, std::convert::Infallible>(response.unwrap());
                                }
                                if path.ends_with("/SendTransaction") {
                                    if let Some(gate) = send_gate {
                                        // Hold the response only after the
                                        // whole request has arrived.
                                        let _ = request.into_body().collect().await;
                                        gate.notified().await;
                                    }
                                }
                                let grpc = hyper::Response::builder()
                                    .header("content-type", "application/grpc");
                                let response = if path.ends_with("/GetTaddressTxids")
                                    && !history_tx.is_empty()
                                {
                                    let message = RawTransaction {
                                        data: history_tx,
                                        height: 150,
                                    };
                                    grpc.header("grpc-status", "0")
                                        .body(Full::new(grpc_frame(&message)))
                                } else if path.ends_with("/GetLightdInfo") {
                                    grpc.header("grpc-status", "0").body(Full::new(grpc_frame(
                                        &LightdInfo {
                                            chain_name: if pq { "regtest" } else { "main" }
                                                .to_string(),
                                            pq_transparent_support,
                                            pq_compact_support,
                                            ..Default::default()
                                        },
                                    )))
                                } else if path.ends_with("/GetAddressUtxosStream") && pq {
                                    let mut frames = vec![];
                                    for row in &utxos.lock().unwrap().address_utxos {
                                        frames.extend_from_slice(&grpc_frame(row));
                                    }
                                    grpc.header("grpc-status", "0")
                                        .body(Full::new(Bytes::from(frames)))
                                } else if path.ends_with("/GetAddressUtxos") && pq {
                                    grpc.header("grpc-status", "0")
                                        .body(Full::new(grpc_frame(&*utxos.lock().unwrap())))
                                } else if path.ends_with("/GetBlock") && pq {
                                    // PQ discovery checks the tip hash after each key's read.
                                    let message = CompactBlock {
                                        height: tip_height,
                                        hash: tip_hash,
                                        ..Default::default()
                                    };
                                    grpc.header("grpc-status", "0")
                                        .body(Full::new(grpc_frame(&message)))
                                } else if path.ends_with("/GetLatestBlock") {
                                    let message = BlockId {
                                        height: tip_height,
                                        hash: tip_hash,
                                    };
                                    grpc.header("grpc-status", "0")
                                        .body(Full::new(grpc_frame(&message)))
                                } else if path.ends_with("/SendTransaction") && accept_broadcast {
                                    grpc.header("grpc-status", "0").body(Full::new(grpc_frame(
                                        &SendResponse {
                                            error_code: 0,
                                            error_message: String::new(),
                                        },
                                    )))
                                } else if path.ends_with("/SendTransaction") && pq {
                                    // The Bonsai index refuses the way a node rejects a transaction.
                                    grpc.header("grpc-status", "0").body(Full::new(grpc_frame(
                                        &SendResponse {
                                            error_code: -26,
                                            error_message: "bad-txns-inputs-spent".into(),
                                        },
                                    )))
                                } else if path.ends_with("/GetTransaction") {
                                    grpc.header("grpc-status", "5")
                                        .header("grpc-message", "not found")
                                        .body(Full::new(Bytes::new()))
                                } else {
                                    grpc.header("grpc-status", "0")
                                        .body(Full::new(Bytes::new()))
                                };
                                Ok::<_, std::convert::Infallible>(response.unwrap())
                            }
                        });
                    let _ = hyper::server::conn::http2::Builder::new(
                        hyper_util::rt::TokioExecutor::new(),
                    )
                    .serve_connection(hyper_util::rt::TokioIo::new(stream), service)
                    .await;
                });
            }
        });
        let url = format!("http://{endpoint}");
        let channel = tonic::transport::Endpoint::from_shared(url.clone())
            .unwrap()
            .connect()
            .await
            .unwrap();
        let _ = rustls::crypto::ring::default_provider().install_default();
        Self {
            client: CompactTxStreamerClient::new(channel.clone()),
            channel,
            url,
            requests,
            range_requests,
            utxos,
            response_gates,
            server,
        }
    }

    pub(crate) fn range_requests(&self) -> Vec<(u64, u64, Vec<i32>)> {
        self.range_requests.lock().unwrap().clone()
    }

    pub(crate) fn set_utxos(
        &self,
        replies: Vec<zcash_client_backend::proto::service::GetAddressUtxosReply>,
    ) {
        self.utxos.lock().unwrap().address_utxos = replies;
    }

    pub(crate) fn requests(&self) -> Vec<String> {
        self.requests
            .lock()
            .unwrap()
            .iter()
            .map(|(path, _)| path.clone())
            .collect()
    }

    #[cfg(feature = "bonsai-hardware")]
    pub(crate) fn peers_for(&self, rpc: &str) -> Vec<std::net::SocketAddr> {
        self.requests
            .lock()
            .unwrap()
            .iter()
            .filter_map(|(path, peer)| path.ends_with(rpc).then_some(*peer))
            .collect()
    }

    /// How many recorded requests called `rpc`, such as `"/GetTransaction"`.
    pub(crate) fn count(&self, rpc: &str) -> usize {
        self.requests()
            .iter()
            .filter(|path| path.ends_with(rpc))
            .count()
    }
}

/// Applies through the production dispatch fence from tests outside its module.
pub(crate) async fn apply_fenced(
    path: &str,
    network: WalletNetwork,
    mode: TransparentLedgerMode,
) -> Result<
    zcash_client_backend::data_api::transparent_ledger::AppliedTransparentPolicy,
    super::SyncError,
> {
    let mut db = crate::wallet::db::open_wallet_db_with_timeout(
        path,
        network,
        crate::wallet::db::SYNC_DB_BUSY_TIMEOUT,
    )
    .map_err(super::SyncError::db)?;
    super::lwd::transparent_lookup::apply_transparent_policy_fenced(
        &mut db,
        path,
        mode,
        std::time::Duration::from_secs(2),
    )
    .await
}

impl Drop for CapturingLwd {
    fn drop(&mut self) {
        self.server.abort();
    }
}

pub(crate) fn grpc_frame(message: &impl Message) -> Bytes {
    let message = message.encode_to_vec();
    let mut frame = vec![0];
    frame.extend_from_slice(&(message.len() as u32).to_be_bytes());
    frame.extend_from_slice(&message);
    Bytes::from(frame)
}

/// Toggles private queries on and off through another connection: applies
/// `PrivateRequired`, then `Public`. The policy generation advances by two
/// while the wallet ends where it started, with public authority, so only the
/// generation check can revoke work captured before the toggle.
pub(crate) fn toggle_private_round_trip(db_path: &str, network: WalletNetwork) {
    let mut db = open_wallet_db_with_timeout(db_path, network, SYNC_DB_BUSY_TIMEOUT).unwrap();
    for mode in [
        TransparentLedgerMode::PrivateRequired,
        TransparentLedgerMode::Public,
    ] {
        db.apply_transparent_policy(mode).unwrap();
    }
}

/// An `on_request` hook that toggles private queries on and off through
/// another connection ([`toggle_private_round_trip`]) when the first `rpc`
/// request arrives, as a settings transition racing an in-flight lane would.
pub(crate) fn transition_on_first(
    rpc: &'static str,
    db_path: &str,
    network: WalletNetwork,
) -> impl Fn(&str) + Send + Sync + 'static {
    let db_path = db_path.to_owned();
    let fired = AtomicBool::new(false);
    move |path| {
        if path.ends_with(rpc) && !fired.swap(true, Ordering::SeqCst) {
            toggle_private_round_trip(&db_path, network);
        }
    }
}

/// Toggles private queries on and off through another connection
/// ([`toggle_private_round_trip`]) right after the first authorized
/// transparent lookup dispatch on this thread, before that RPC or any other
/// request of its batch is polled. The transition lands between two requests
/// of one concurrent batch, which a per-batch check cannot see.
pub(crate) fn transition_on_first_dispatch(
    db_path: &str,
    network: WalletNetwork,
) -> super::lwd::transparent_lookup::test_hooks::DispatchHook {
    let db_path = db_path.to_owned();
    let mut fired = false;
    super::lwd::transparent_lookup::test_hooks::on_dispatch(move || {
        if !std::mem::replace(&mut fired, true) {
            toggle_private_round_trip(&db_path, network);
        }
    })
}

/// Like [`transition_on_first_dispatch`], but on every authorized dispatch:
/// each one advances the generation while keeping public authority.
pub(crate) fn transition_on_every_dispatch(
    db_path: &str,
    network: WalletNetwork,
) -> super::lwd::transparent_lookup::test_hooks::DispatchHook {
    let db_path = db_path.to_owned();
    super::lwd::transparent_lookup::test_hooks::on_dispatch(move || {
        toggle_private_round_trip(&db_path, network);
    })
}
