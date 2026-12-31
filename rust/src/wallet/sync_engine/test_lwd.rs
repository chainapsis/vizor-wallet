//! A request-recording lightwalletd for privacy-boundary tests.

use std::sync::{
    atomic::{AtomicBool, Ordering},
    Arc, Mutex,
};

use bytes::Bytes;
use http_body_util::{BodyExt, Full};
use hyper::service::service_fn;
use incrementalmerkletree::frontier::CommitmentTree;
use orchard::{note::ExtractedNoteCommitment, tree::MerkleHashOrchard};
use prost::Message;
use tonic::transport::Channel;
use zcash_client_backend::data_api::transparent_ledger::{
    TransparentLedgerMode, TransparentLedgerWrite,
};
use zcash_client_backend::proto::compact_formats::{CompactBlock, CompactTx};
use zcash_client_backend::proto::recovery::{self, block::Selector};
use zcash_client_backend::proto::service::{
    compact_tx_streamer_client::CompactTxStreamerClient, BlockId, BlockRange, LightdInfo, PoolType,
    RawTransaction, SendResponse, TreeState, TxFilter,
};
use zcash_client_backend::recovery::zakura_recovery_tree::{Leaf, Pool, RecoveryFrontier};

use zcash_primitives::merkle_tree::{write_commitment_tree, HashSer};

use crate::wallet::{db::open_wallet_db_with_timeout, network::WalletNetwork};

use super::SYNC_DB_BUSY_TIMEOUT;

type OnRequest = Arc<dyn Fn(&str) + Send + Sync>;

/// Transactions `GetTransaction` answers, by txid: raw bytes and height.
type Served = Arc<std::collections::HashMap<[u8; 32], (Vec<u8>, u64)>>;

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
    /// The raw transaction of every `SendTransaction`, in arrival order.
    sent: Arc<Mutex<Vec<Vec<u8>>>>,
    utxos: Arc<Mutex<zcash_client_backend::proto::service::GetAddressUtxosReplyList>>,
    blocks: Arc<Mutex<Vec<CompactBlock>>>,
    response_gates: Arc<Mutex<std::collections::HashMap<&'static str, Arc<tokio::sync::Notify>>>>,
    server: tokio::task::JoinHandle<()>,
}

/// A complete payment encoding for route checks. The test server never verifies signatures.
pub(crate) fn v5_payment(branch_id: u32) -> Vec<u8> {
    use transparent::{
        address::Script,
        bundle::{self, OutPoint, TxIn, TxOut},
    };
    use zcash_primitives::transaction::{Authorized, TransactionData, TxVersion};
    use zcash_protocol::{consensus::BranchId, value::Zatoshis};

    let tx = TransactionData::<Authorized>::from_parts(
        TxVersion::V5,
        BranchId::Nu8,
        0,
        3_685_030.into(),
        Some(bundle::Bundle {
            vin: vec![TxIn::from_parts(
                OutPoint::new([1; 32], 0),
                Script::default(),
                u32::MAX,
            )],
            vout: vec![TxOut::new(
                Zatoshis::from_u64(1).unwrap(),
                Script::default(),
            )],
            authorization: bundle::Authorized,
        }),
        None,
        None,
        None,
    )
    .freeze()
    .unwrap();
    let mut raw = Vec::new();
    tx.write(&mut raw).unwrap();
    raw[8..12].copy_from_slice(&branch_id.to_le_bytes());
    raw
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
            WalletNetwork::Main,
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
            WalletNetwork::Main,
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

    /// A real successful broadcast response for durable operation recovery tests
    /// on mainnet.
    pub(crate) async fn start_for_broadcast(tip_height: u64) -> Self {
        Self::start_for_broadcast_on(WalletNetwork::Main, tip_height).await
    }

    /// A real successful broadcast response for durable operation recovery tests
    /// on `network`.
    pub(crate) async fn start_for_broadcast_on(network: WalletNetwork, tip_height: u64) -> Self {
        Self::start_inner(
            network,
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
        Self::start_for_held_broadcast_on(WalletNetwork::Main, tip_height).await
    }

    pub(crate) async fn start_for_held_broadcast_on(
        network: WalletNetwork,
        tip_height: u64,
    ) -> (Self, Arc<tokio::sync::Notify>) {
        let gate = Arc::new(tokio::sync::Notify::new());
        let lwd = Self::start_inner(
            network,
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
            WalletNetwork::Main,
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

    /// Serves the chain and note trees given to [`Self::set_blocks`]. The reply to the first
    /// `SendTransaction` gets lost.
    pub(crate) async fn start_for_key_switch() -> Self {
        let lost = AtomicBool::new(false);
        Self::start_inner_config(
            WalletNetwork::Regtest,
            Vec::new(),
            0,
            |_| {},
            move || lost.swap(true, Ordering::Relaxed),
            None,
            Served::default(),
            vec![0; 32],
            false,
        )
        .await
    }

    #[allow(clippy::too_many_arguments)]
    async fn start_inner(
        network: WalletNetwork,
        history_tx: Vec<u8>,
        tip_height: u64,
        on_request: impl Fn(&str) + Send + Sync + 'static,
        accept_broadcast: bool,
        send_gate: Option<Arc<tokio::sync::Notify>>,
        served: Served,
        tip_hash: Vec<u8>,
    ) -> Self {
        Self::start_inner_config(
            network,
            history_tx,
            tip_height,
            on_request,
            move || accept_broadcast,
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

    #[cfg(feature = "bonsai-hardware")]
    pub(crate) async fn start_for_bonsai_receipt(history_tx: Vec<u8>, tip_height: u64) -> Self {
        Self::start_inner_config(
            WalletNetwork::Regtest,
            history_tx,
            tip_height,
            |_| {},
            || true,
            None,
            Served::default(),
            vec![0; 32],
            true,
        )
        .await
    }

    pub(crate) async fn start_for_bonsai_at_tip(tip_height: u64, tip_hash: [u8; 32]) -> Self {
        Self::start_for_bonsai_on(WalletNetwork::Regtest, tip_height, tip_hash).await
    }

    pub(crate) async fn start_for_bonsai_on(
        network: WalletNetwork,
        tip_height: u64,
        tip_hash: [u8; 32],
    ) -> Self {
        Self::start_inner_config(
            network,
            Vec::new(),
            tip_height,
            |_| {},
            || true,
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
            WalletNetwork::Regtest,
            Vec::new(),
            tip_height,
            on_request,
            || true,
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
            WalletNetwork::Regtest,
            Vec::new(),
            tip_height,
            |_| {},
            || false,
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
            WalletNetwork::Regtest,
            vec![],
            tip_height,
            |_| {},
            || true,
            None,
            served,
            vec![0; 32],
            true,
        )
        .await
    }

    /// Accept the funding transaction, then refuse the dependent payment.
    pub(crate) async fn start_for_bonsai_rejecting_payment(tip_height: u64) -> Self {
        let first = AtomicBool::new(true);
        Self::start_inner_config(
            WalletNetwork::Regtest,
            Vec::new(),
            tip_height,
            |_| {},
            move || first.swap(false, Ordering::Relaxed),
            None,
            Served::default(),
            vec![0; 32],
            true,
        )
        .await
    }

    #[allow(clippy::too_many_arguments)]
    async fn start_inner_config(
        network: WalletNetwork,
        history_tx: Vec<u8>,
        tip_height: u64,
        on_request: impl Fn(&str) + Send + Sync + 'static,
        accept_broadcast: impl Fn() -> bool + Send + Sync + 'static,
        send_gate: Option<Arc<tokio::sync::Notify>>,
        served: Served,
        tip_hash: Vec<u8>,
        pq: bool,
    ) -> Self {
        let requests = Arc::new(Mutex::new(Vec::new()));
        let utxos = Arc::new(Mutex::new(
            zcash_client_backend::proto::service::GetAddressUtxosReplyList::default(),
        ));
        let served_utxos = utxos.clone();
        let blocks = Arc::new(Mutex::new(Vec::<CompactBlock>::new()));
        let served_blocks = blocks.clone();
        let response_gates = Arc::new(Mutex::new(std::collections::HashMap::<
            &'static str,
            Arc<tokio::sync::Notify>,
        >::new()));
        let server_gates = response_gates.clone();
        let recorded = requests.clone();
        let sent = Arc::new(Mutex::new(Vec::new()));
        let server_sent = sent.clone();
        let accept_broadcast = Arc::new(accept_broadcast);
        let on_request: OnRequest = Arc::new(on_request);
        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let endpoint = listener.local_addr().unwrap();
        let server = tokio::spawn(async move {
            loop {
                let (stream, peer) = listener.accept().await.unwrap();
                let recorded = recorded.clone();
                let sent = server_sent.clone();
                let accept_broadcast = accept_broadcast.clone();
                let utxos = served_utxos.clone();
                let blocks = served_blocks.clone();
                let response_gates = server_gates.clone();
                let on_request = on_request.clone();
                let history_tx = history_tx.clone();
                let send_gate = send_gate.clone();
                let served = served.clone();
                let tip_hash = tip_hash.clone();
                tokio::spawn(async move {
                    let service = service_fn(
                        move |request: hyper::Request<hyper::body::Incoming>| {
                            let path = request.uri().path().to_owned();
                            recorded.lock().unwrap().push((path.clone(), peer));
                            on_request(&path);
                            let accept = path.ends_with("/SendTransaction") && accept_broadcast();
                            let response_gate = response_gates
                                .lock()
                                .unwrap()
                                .iter()
                                .find(|(rpc, _)| path.ends_with(**rpc))
                                .map(|(_, gate)| gate.clone());
                            let history_tx = history_tx.clone();
                            let utxos = utxos.clone();
                            let blocks = blocks.lock().unwrap().clone();
                            let send_gate = send_gate.clone();
                            let served = served.clone();
                            let (tip_height, tip_hash) = blocks.last().map_or_else(
                                || (tip_height, tip_hash.clone()),
                                |tip| (tip.height, tip.hash.clone()),
                            );
                            let sent = sent.clone();
                            async move {
                                if let Some(gate) = response_gate {
                                    gate.notified().await;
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
                                let chain_rpc = path.rsplit('/').next().filter(|rpc| {
                                    [
                                        "GetBlock",
                                        "GetBlockRange",
                                        "GetBlockRangeNullifiers",
                                        "GetTreeState",
                                        "GetRecoveryTreeState",
                                    ]
                                    .contains(rpc)
                                });
                                if let Some(rpc) = chain_rpc.filter(|_| !blocks.is_empty()) {
                                    let body = request.into_body().collect().await.unwrap();
                                    let body = body.to_bytes().slice(5..);
                                    let reply = match rpc {
                                        "GetBlockRange" => {
                                            block_range(&blocks, BlockRange::decode(body).unwrap())
                                        }
                                        "GetBlockRangeNullifiers" => block_range(
                                            &blocks.iter().map(nullifiers).collect::<Vec<_>>(),
                                            BlockRange {
                                                pool_types: vec![],
                                                ..BlockRange::decode(body).unwrap()
                                            },
                                        ),
                                        "GetBlock" => {
                                            let height = BlockId::decode(body).unwrap().height;
                                            let block = blocks.iter().find(|b| b.height == height);
                                            grpc_frame(block.unwrap())
                                        }
                                        "GetTreeState" => grpc_frame(&chain_state(
                                            &blocks,
                                            BlockId::decode(body).unwrap(),
                                        )),
                                        _ => {
                                            let block = recovery::Block::decode(body).unwrap();
                                            let block = block.selector.unwrap();
                                            grpc_frame(&tree_state(network, &blocks, block))
                                        }
                                    };
                                    return Ok(hyper::Response::builder()
                                        .header("content-type", "application/grpc")
                                        .header("grpc-status", "0")
                                        .body(Full::new(reply))
                                        .unwrap());
                                }
                                // The SDK checks the genesis parent of Testnet block one
                                // before accepting a PQ index advertised as "test".
                                if pq
                                    && network == WalletNetwork::Test
                                    && path.ends_with("/GetBlock")
                                {
                                    let block =
                                        request.into_body().collect().await.ok().and_then(|body| {
                                            BlockId::decode(body.to_bytes().get(5..)?).ok()
                                        });
                                    if block.is_some_and(|id| id.height == 1) {
                                        let first = CompactBlock {
                                            height: 1,
                                            prev_hash: vec![
                                                56, 44, 74, 51, 38, 97, 199, 237, 6, 113, 243, 42,
                                                52, 215, 36, 97, 159, 8, 108, 97, 135, 59, 206,
                                                124, 153, 133, 157, 217, 146, 10, 166, 5,
                                            ],
                                            ..Default::default()
                                        };
                                        return Ok(hyper::Response::builder()
                                            .header("content-type", "application/grpc")
                                            .header("grpc-status", "0")
                                            .body(Full::new(grpc_frame(&first)))
                                            .unwrap());
                                    }
                                } else if path.ends_with("/SendTransaction") {
                                    let body = request.into_body().collect().await;
                                    if let Some(raw) = body.ok().and_then(|body| {
                                        RawTransaction::decode(body.to_bytes().get(5..)?).ok()
                                    }) {
                                        sent.lock().unwrap().push(raw.data);
                                    }
                                    if let Some(gate) = send_gate {
                                        // Hold the response only after the
                                        // whole request has arrived.
                                        gate.notified().await;
                                    }
                                }
                                let grpc = hyper::Response::builder()
                                    .header("content-type", "application/grpc");
                                let response = if (path.ends_with("/GetTaddressTxids")
                                    || (pq && path.ends_with("/GetTaddressTransactions")))
                                    && !history_tx.is_empty()
                                {
                                    let message = RawTransaction {
                                        data: history_tx,
                                        height: if pq { tip_height } else { 150 },
                                    };
                                    grpc.header("grpc-status", "0")
                                        .body(Full::new(grpc_frame(&message)))
                                } else if path.ends_with("/GetLightdInfo") {
                                    let chain_name = match network {
                                        WalletNetwork::Main => "main",
                                        WalletNetwork::Test => "test",
                                        WalletNetwork::Regtest => "regtest",
                                    };
                                    let consensus_branch_id = u32::try_from(tip_height)
                                        .ok()
                                        .filter(|&height| height > 0)
                                        .map(|height| {
                                            let branch = zcash_protocol::consensus::BranchId::for_height(
                                                &network,
                                                zcash_protocol::consensus::BlockHeight::from_u32(
                                                    height,
                                                ),
                                            );
                                            format!("{:08x}", u32::from(branch))
                                        })
                                        .unwrap_or_default();
                                    grpc.header("grpc-status", "0").body(Full::new(grpc_frame(
                                        &LightdInfo {
                                            chain_name: chain_name.to_string(),
                                            block_height: tip_height,
                                            consensus_branch_id: if pq {
                                                format!(
                                                    "{:08x}",
                                                    u32::from(
                                                        zcash_protocol::consensus::BranchId::Nu8
                                                    )
                                                )
                                            } else {
                                                consensus_branch_id
                                            },
                                            pq_transparent_support: pq,
                                            pq_shielded_support: true,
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
                                } else if accept {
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
            sent,
            utxos,
            blocks,
            response_gates,
            server,
        }
    }

    pub(crate) fn set_utxos(
        &self,
        replies: Vec<zcash_client_backend::proto::service::GetAddressUtxosReply>,
    ) {
        self.utxos.lock().unwrap().address_utxos = replies;
    }

    /// Serves a chain of `blocks`, from the first height on, and its note trees.
    pub(crate) fn set_blocks(&self, blocks: Vec<CompactBlock>) {
        *self.blocks.lock().unwrap() = blocks;
    }

    /// The raw transactions `SendTransaction` received, in arrival order.
    pub(crate) fn sent_transactions(&self) -> Vec<Vec<u8>> {
        self.sent.lock().unwrap().clone()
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

/// The frames of the `blocks` in `range`, which carry opaque payloads only if it asks for them.
fn block_range(blocks: &[CompactBlock], range: BlockRange) -> Bytes {
    let payloads = range
        .pool_types()
        .any(|pool| pool == PoolType::IronwoodOpaquePayloads);
    let heights = range.start.unwrap().height..=range.end.unwrap().height;
    let wanted = blocks
        .iter()
        .filter(|block| heights.contains(&block.height));
    let sent = wanted.map(|block| {
        let mut block = block.clone();
        block.ironwood_opaque_payloads_included = payloads;
        if !payloads {
            let slots = block
                .vtx
                .iter_mut()
                .flat_map(CompactTx::ironwood_payloads_mut);
            slots.for_each(Vec::clear);
        }
        block
    });
    sent.flat_map(|block| grpc_frame(&block)).collect()
}

/// What `GetBlockRangeNullifiers` leaves of `block`.
fn nullifiers(block: &CompactBlock) -> CompactBlock {
    let mut block = block.clone();
    block.ironwood_opaque_payloads_included = false;
    for tx in &mut block.vtx {
        for split in &mut tx.ironwood_join_splits {
            split.outputs.clear();
        }
        tx.outputs.clear();
        for action in tx.actions.iter_mut().chain(&mut tx.ironwood_actions) {
            action.cmx.clear();
            action.ephemeral_key.clear();
            action.ciphertext.clear();
        }
    }
    block
}

/// `tree` as lightwalletd sends it.
fn tree_hex<N: HashSer>(tree: &CommitmentTree<N, 32>) -> String {
    let mut bytes = vec![];
    write_commitment_tree(tree, &mut bytes).unwrap();
    hex::encode(bytes)
}

pub(crate) fn ironwood_outputs(
    tx: &CompactTx,
) -> impl Iterator<Item = zcash_client_backend::proto::ironwood::IronwoodOutput<'_>> {
    use zcash_client_backend::proto::ironwood::IronwoodProjection;
    tx.validated_ironwood(IronwoodProjection::Supplemental)
        .expect("valid fixture outputs")
        .outputs()
}

/// The note commitment trees after the one of `blocks` with this `id`, or before the first.
fn chain_state(blocks: &[CompactBlock], id: BlockId) -> TreeState {
    let display = |hash: &[u8]| hash.iter().rev().copied().collect::<Vec<_>>();
    let last = blocks
        .iter()
        .position(|block| block.height == id.height || display(&block.hash) == id.hash);
    let blocks_before = &blocks[..last.map_or(0, |last| last + 1)];
    let tree = |ironwood: bool| {
        let mut tree = CommitmentTree::<MerkleHashOrchard, 32>::empty();
        for tx in blocks_before.iter().flat_map(|block| &block.vtx) {
            let mut append = |bytes: &[u8]| {
                let cmx = ExtractedNoteCommitment::from_bytes(bytes.try_into().unwrap());
                tree.append(MerkleHashOrchard::from_cmx(&cmx.unwrap()))
                    .unwrap();
            };
            if ironwood {
                for output in ironwood_outputs(tx) {
                    append(output.cmx);
                }
            } else {
                for action in &tx.actions {
                    append(&action.cmx);
                }
            }
        }
        tree_hex(&tree)
    };
    let mut sapling = CommitmentTree::<sapling_crypto::Node, 32>::empty();
    for output in (blocks_before.iter().flat_map(|block| &block.vtx)).flat_map(|tx| &tx.outputs) {
        let cmu = sapling_crypto::note::ExtractedNoteCommitment::from_bytes(
            output.cmu[..].try_into().unwrap(),
        )
        .unwrap();
        sapling
            .append(sapling_crypto::Node::from_cmu(&cmu))
            .unwrap();
    }
    let (height, hash) = blocks_before.last().map_or_else(
        || (blocks[0].height - 1, &blocks[0].prev_hash),
        |last| (last.height, &last.hash),
    );
    TreeState {
        network: "regtest".into(),
        height,
        hash: hex::encode(display(hash)),
        sapling_tree: tree_hex(&sapling),
        orchard_tree: tree(false),
        ironwood_tree: tree(true),
        ..Default::default()
    }
}

/// The note trees after the selected one of `blocks`.
fn tree_state(
    network: WalletNetwork,
    blocks: &[CompactBlock],
    selector: Selector,
) -> recovery::TreeState {
    let last = blocks.iter().position(|block| match &selector {
        Selector::Height(height) => block.height == u64::from(*height),
        Selector::Hash(hash) => block.hash == *hash,
    });
    let blocks = &blocks[..=last.unwrap()];
    let transactions = || blocks.iter().flat_map(|block| &block.vtx);
    let state = |pool, leaves: Vec<Leaf>| {
        let mut tree = RecoveryFrontier::new(pool);
        for leaf in &leaves {
            tree.append(leaf).unwrap();
        }
        Some(recovery::PoolState {
            notes: tree.notes(),
            root: tree.root().map(|root| root.to_vec()),
            frontier: tree.to_bytes(),
        })
    };
    let sapling = transactions().flat_map(|tx| &tx.outputs).map(|output| {
        Leaf::sapling(
            output.cmu[..].try_into().unwrap(),
            output.ephemeral_key[..].try_into().unwrap(),
            output.ciphertext[..].try_into().unwrap(),
        )
    });
    let orchard = transactions().flat_map(|tx| &tx.actions).map(|action| {
        Leaf::orchard(
            action.cmx[..].try_into().unwrap(),
            action.nullifier[..].try_into().unwrap(),
            action.ephemeral_key[..].try_into().unwrap(),
            action.ciphertext[..].try_into().unwrap(),
        )
    });
    let ironwood = (transactions().flat_map(ironwood_outputs)).map(|action| {
        Leaf::ironwood(
            action.cmx[..].try_into().unwrap(),
            action.nullifier[..].try_into().unwrap(),
        )
    });
    let tip = blocks.last().unwrap();
    recovery::TreeState {
        network: match network {
            WalletNetwork::Test => "Testnet",
            WalletNetwork::Regtest => "Regtest",
            WalletNetwork::Main => "Mainnet",
        }
        .into(),
        height: tip.height as u32,
        hash: tip.hash.clone(),
        sapling: state(Pool::Sapling, sapling.collect()),
        orchard: state(Pool::Orchard, orchard.collect()),
        ironwood: state(Pool::Ironwood, ironwood.collect()),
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

/// Compare the wallet's two views of a mined JoinSplit with what it signed.
pub(crate) async fn assert_joinsplit_views(
    server: &CapturingLwd,
    block: &CompactBlock,
    tx: &zcash_primitives::transaction::Transaction,
) {
    use zcash_primitives::transaction::v7::pq_shielded::Operation;
    let bundle = match tx.pq_shielded().unwrap() {
        Operation::KeySwitch { ironwood, .. } | Operation::Payment { ironwood, .. } => ironwood,
        _ => panic!("expected an Ironwood key switch or payment"),
    };
    let height = u32::from(block.height());
    let projected =
        super::lwd::download_nullifiers(&mut server.client.clone(), height, height, true)
            .await
            .unwrap();
    let [probe] = projected.as_slice() else {
        panic!("expected a single nullifier block");
    };
    assert_eq!(probe.hash, block.hash);
    let matches = |item: &&CompactTx| item.txid == tx.txid().as_ref();
    let full = block.vtx.iter().find(matches).unwrap();
    let spends = probe.vtx.iter().find(matches).unwrap();
    assert_eq!(full.ironwood_join_splits.len(), bundle.joinsplits().len());
    assert_eq!(spends.ironwood_join_splits.len(), bundle.joinsplits().len());
    for (i, signed) in bundle.joinsplits().iter().enumerate() {
        let compact = &full.ironwood_join_splits[i];
        let projected = &spends.ironwood_join_splits[i];
        assert!(projected.outputs.is_empty());
        assert_eq!(projected.nullifiers, compact.nullifiers);
        assert!(compact
            .nullifiers
            .iter()
            .map(Vec::as_slice)
            .eq(signed.nullifiers.iter().map(|nf| nf.to_bytes())));
        assert_eq!(compact.outputs.len(), signed.outputs.len());
        for (output, expected) in compact.outputs.iter().zip(&signed.outputs) {
            assert_eq!(output.cmx, expected.cmx().to_bytes());
            assert_eq!(output.ephemeral_key, expected.ephemeral_key().0);
            assert_eq!(output.ciphertext, expected.enc_ciphertext()[..52]);
        }
    }
    assert!(ironwood_outputs(full)
        .map(|o| o.opaque_payload)
        .eq(bundle.payloads().iter().map(|p| p.as_bytes())));
}
