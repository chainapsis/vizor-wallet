//! Recovery uses durable wallet evidence, including after a fresh process starts.
use super::*;
use crate::wallet::sync::{store_and_broadcast_signed_pczts, StoreAndBroadcastPcztsResult};
use std::sync::{Arc, Mutex};
use transparent::bundle::OutPoint;
use zcash_primitives::transaction::{Transaction, TransactionBranch};

struct Signed {
    proof: Vec<u8>,
    signature: Vec<u8>,
    tx: Transaction,
    raw: Vec<u8>,
}

impl Signed {
    fn new(prevout: OutPoint, value: u64) -> Self {
        Self::with_key(
            prevout,
            value,
            secp256k1::SecretKey::from_secret_bytes([7; 32]).unwrap(),
        )
    }

    fn with_key(prevout: OutPoint, value: u64, key: secp256k1::SecretKey) -> Self {
        Self::on_branch(prevout, value, key, None)
    }

    fn on_branch(
        prevout: OutPoint,
        value: u64,
        key: secp256k1::SecretKey,
        branch: Option<TransactionBranch>,
    ) -> Self {
        let (proof, signature, _) =
            super::tests::signed_pczt_on_branch(200, key, prevout, value, branch);
        let finalized = pczt::roles::spend_finalizer::SpendFinalizer::new(
            crate::wallet::sync::parse_payment_pczt(&signature).unwrap(),
        )
        .finalize_spends()
        .unwrap();
        let tx = pczt::roles::tx_extractor::TransactionExtractor::new(finalized)
            .extract()
            .unwrap();
        let mut raw = Vec::new();
        tx.write(&mut raw).unwrap();
        Self {
            proof,
            signature,
            tx,
            raw,
        }
    }
}

struct Wallet {
    _directory: tempfile::TempDir,
    path: String,
    signed: Vec<Signed>,
}

/// Signing has consumed the proposal, but completion still owns its input lock.
struct SignedProposal {
    id: u64,
    flow: String,
}

impl SignedProposal {
    fn new(wallet: &Wallet) -> Self {
        use crate::wallet::sync::{proposal_locks, StoredProposalLock, PROPOSAL_STORE};
        use zcash_client_backend::wallet::{LockOwner, OutputRef};
        use zcash_protocol::PoolType;
        let inputs = vec![OutputRef::new(
            zcash_primitives::transaction::TxId::from_bytes([1; 32]),
            PoolType::TRANSPARENT,
            0,
        )];
        let id = {
            let mut store = PROPOSAL_STORE.lock().unwrap();
            let id = store.next_id;
            store.next_id += 1;
            id
        };
        let flow = format!("mined-recovery-{id}");
        let mut owner_bytes = [0; 32];
        owner_bytes[..8].copy_from_slice(&id.to_le_bytes());
        let owner = LockOwner::new(owner_bytes);
        proposal_locks::persist(
            &wallet.path,
            owner,
            &inputs,
            wallet.signed[0].tx.expiry_height(),
        )
        .unwrap();
        PROPOSAL_STORE.lock().unwrap().locks.insert(
            id,
            StoredProposalLock {
                inputs,
                network: WalletNetwork::Regtest,
                db_path: wallet.path.clone(),
                owner,
                send_flow_id: flow.clone(),
            },
        );
        Self { id, flow }
    }

    async fn recover(
        &self,
        wallet: &Wallet,
        signature: Vec<u8>,
    ) -> Result<StoreAndBroadcastPcztsResult, WalletFailure> {
        crate::wallet::sync::store_and_broadcast_signed_pczts_for_proposal(
            &wallet.path,
            "http://127.0.0.1:1",
            WalletNetwork::Regtest,
            self.id,
            &self.flow,
            &[wallet.signed[0].proof.clone()],
            &[signature],
            None,
            None,
        )
        .await
    }

    async fn recover_batch(
        &self,
        wallet: &Wallet,
        url: &str,
    ) -> Result<StoreAndBroadcastPcztsResult, WalletFailure> {
        crate::wallet::sync::store_and_broadcast_signed_pczts_for_proposal(
            &wallet.path,
            url,
            WalletNetwork::Regtest,
            self.id,
            &self.flow,
            &wallet
                .signed
                .iter()
                .map(|s| s.proof.clone())
                .collect::<Vec<_>>(),
            &wallet
                .signed
                .iter()
                .map(|s| s.signature.clone())
                .collect::<Vec<_>>(),
            None,
            None,
        )
        .await
    }

    fn assert_retained(&self, wallet: &Wallet, retained: bool) {
        let has_lock = crate::wallet::sync::PROPOSAL_STORE
            .lock()
            .unwrap()
            .locks
            .contains_key(&self.id);
        assert_eq!(has_lock, retained, "proposal retry capability");
        let conn = rusqlite::Connection::open(&wallet.path).unwrap();
        let count: u32 = conn
            .query_row("SELECT COUNT(*) FROM vizor_send_proposal_locks", [], |r| {
                r.get(0)
            })
            .unwrap();
        assert_eq!(count, u32::from(retained), "durable input reservation");
    }
}

impl Drop for SignedProposal {
    fn drop(&mut self) {
        if let Ok(mut store) = crate::wallet::sync::PROPOSAL_STORE.lock() {
            store.locks.remove(&self.id);
        }
    }
}

impl Wallet {
    fn new(batch: bool) -> Self {
        let directory = tempfile::tempdir().unwrap();
        let path = directory
            .path()
            .join("wallet.db")
            .to_str()
            .unwrap()
            .to_owned();
        crate::wallet::keys::ensure_db_initialized(&path, WalletNetwork::Regtest).unwrap();
        // Pending-transaction storage requires the wallet's observed chain tip.
        use zcash_client_backend::data_api::WalletWrite;
        let mut db = crate::wallet::db::open_wallet_db_with_timeout(
            &path,
            WalletNetwork::Regtest,
            WALLET_DB_BUSY_TIMEOUT,
        )
        .unwrap();
        db.update_chain_tip(zcash_protocol::consensus::BlockHeight::from_u32(205))
            .unwrap();
        drop(db);
        let first = Signed::new(OutPoint::new([1; 32], 0), 1_000_000);
        let mut signed = vec![first];
        if batch {
            signed.push(Signed::new(
                OutPoint::new(*signed[0].tx.txid().as_ref(), 0),
                990_000,
            ));
        }
        Self {
            _directory: directory,
            path,
            signed,
        }
    }

    /// Like [`Self::new`], but a real account owns the signing key and the
    /// funding output, so the broadcast authorization check accepts the
    /// signed inputs, as it does for a wallet's own hardware-signed spends.
    fn funded(batch: bool) -> Self {
        Self::funded_on_branch(batch, None)
    }

    fn funded_on_branch(batch: bool, branch: Option<TransactionBranch>) -> Self {
        use secrecy::ExposeSecret as _;
        use transparent::{
            address::TransparentAddress, bundle::TxOut, keys::NonHardenedChildIndex,
        };
        use zcash_client_backend::{
            data_api::{InputSource as _, WalletWrite},
            wallet::WalletTransparentOutput,
        };
        use zcash_protocol::{consensus::BlockHeight, value::Zatoshis};
        let directory = tempfile::tempdir().unwrap();
        let path = directory
            .path()
            .join("wallet.db")
            .to_str()
            .unwrap()
            .to_owned();
        let seed = crate::wallet::keys::mnemonic_to_seed(&crate::wallet::keys::generate_mnemonic())
            .unwrap();
        crate::wallet::keys::init_db_and_create_account(
            &path,
            WalletNetwork::Regtest,
            &seed,
            Some(100),
            "mined recovery",
        )
        .unwrap();
        let key = zcash_keys::keys::UnifiedSpendingKey::from_seed(
            &WalletNetwork::Regtest,
            seed.expose_secret(),
            zip32::AccountId::ZERO,
        )
        .unwrap()
        .transparent()
        .derive_external_secret_key(NonHardenedChildIndex::ZERO)
        .unwrap();
        let address = TransparentAddress::from_pubkey(&key.public_key());
        // Pending-transaction storage requires the wallet's observed chain tip.
        let mut db = crate::wallet::db::open_wallet_db_with_timeout(
            &path,
            WalletNetwork::Regtest,
            WALLET_DB_BUSY_TIMEOUT,
        )
        .unwrap();
        db.update_chain_tip(BlockHeight::from_u32(205)).unwrap();
        let funding = OutPoint::new([1; 32], 0);
        db.put_received_transparent_utxo(
            &WalletTransparentOutput::from_parts(
                funding.clone(),
                TxOut::new(Zatoshis::const_from_u64(1_000_000), address.script().into()),
                Some(BlockHeight::from_u32(150)),
                None,
                None,
                None,
            )
            .unwrap(),
        )
        .unwrap();
        assert!(db
            .get_unspent_transparent_output(&funding, BlockHeight::from_u32(206).into())
            .unwrap()
            .is_some());
        drop(db);
        let first = Signed::on_branch(funding, 1_000_000, key, branch);
        let mut signed = vec![first];
        if batch {
            // Chained: the second spends the first's output to the same key.
            signed.push(Signed::on_branch(
                OutPoint::new(*signed[0].tx.txid().as_ref(), 0),
                990_000,
                key,
                branch,
            ));
        }
        Self {
            _directory: directory,
            path,
            signed,
        }
    }

    fn store(&self, index: usize, raw: Option<&[u8]>, mined: Option<u32>) {
        let conn = open_wallet_raw_conn_with_timeout(&self.path, WALLET_DB_BUSY_TIMEOUT).unwrap();
        conn.execute(
            "INSERT INTO transactions (txid, raw, mined_height, min_observed_height) VALUES (?1, ?2, ?3, 200)",
            params![self.signed[index].tx.txid().as_ref(), raw, mined],
        )
        .unwrap();
    }

    fn checkpoint(&self, operation_id: &str, kind: &str) {
        checkpoint_batch(
            &self.path,
            WalletNetwork::Regtest,
            operation_id,
            "account-1",
            kind,
            if matches!(kind, "send" | "shield") {
                None
            } else {
                Some("deposit-1")
            },
            &self
                .signed
                .iter()
                .map(|s| s.proof.clone())
                .collect::<Vec<_>>(),
            &self
                .signed
                .iter()
                .map(|s| s.signature.clone())
                .collect::<Vec<_>>(),
        )
        .unwrap();
    }

    async fn recover(&self, url: &str) -> Result<StoreAndBroadcastPcztsResult, WalletFailure> {
        store_and_broadcast_signed_pczts(
            &self.path,
            url,
            WalletNetwork::Regtest,
            &self
                .signed
                .iter()
                .map(|s| s.proof.clone())
                .collect::<Vec<_>>(),
            &self
                .signed
                .iter()
                .map(|s| s.signature.clone())
                .collect::<Vec<_>>(),
            None,
            None,
        )
        .await
    }
}

/// Counts every RPC and provides accepted, rejected, or ambiguous submissions.
#[derive(Clone)]
struct Lightwalletd {
    tip: u64,
    // Override only GetLightdInfo, independently of any cached GetLatestBlock.
    branch: Arc<Mutex<Option<u32>>>,
    info_heights: Arc<Mutex<Vec<u64>>>,
    /// Tips served before [`Self::tip`], one per request.
    next_tips: Arc<Mutex<Vec<u64>>>,
    probe_writer: Arc<Mutex<Option<String>>>,
    // Hold a competing write from the submission lookup until the next lookup.
    block_submission: Arc<Mutex<Option<rusqlite::Connection>>>,
    tip_unavailable: Arc<Mutex<bool>>,
    responses: Arc<Mutex<Vec<i32>>>,
    calls: Arc<Mutex<Vec<&'static str>>>,
    submitted: Arc<Mutex<Vec<Vec<u8>>>>,
}

impl tonic::server::NamedService for Lightwalletd {
    const NAME: &'static str = "cash.z.wallet.sdk.rpc.CompactTxStreamer";
}

impl tower_service::Service<http::Request<tonic::body::Body>> for Lightwalletd {
    type Response = http::Response<tonic::body::Body>;
    type Error = std::convert::Infallible;
    type Future = futures::future::BoxFuture<'static, Result<Self::Response, Self::Error>>;

    fn poll_ready(
        &mut self,
        _: &mut std::task::Context<'_>,
    ) -> std::task::Poll<Result<(), Self::Error>> {
        std::task::Poll::Ready(Ok(()))
    }

    fn call(&mut self, req: http::Request<tonic::body::Body>) -> Self::Future {
        use http_body_util::BodyExt;
        use prost::Message;
        let this = self.clone();
        Box::pin(async move {
            let message = if req.uri().path().ends_with("/GetLatestBlock")
                || req.uri().path().ends_with("/GetLightdInfo")
            {
                this.calls.lock().unwrap().push("tip");
                if let Some(db) = this.block_submission.lock().unwrap().as_ref() {
                    match this.calls.lock().unwrap().len() {
                        2 => db.execute_batch("BEGIN IMMEDIATE").unwrap(),
                        3 => db.execute_batch("ROLLBACK").unwrap(),
                        _ => {}
                    }
                }
                if let Some(path) = this.probe_writer.lock().unwrap().as_ref() {
                    let db = rusqlite::Connection::open(path).unwrap();
                    db.busy_timeout(std::time::Duration::ZERO).unwrap();
                    db.execute_batch("BEGIN IMMEDIATE; ROLLBACK;")
                        .expect("network discovery must leave the wallet writer free");
                }
                if *this.tip_unavailable.lock().unwrap() {
                    return Ok(http::Response::builder()
                        .header("content-type", "application/grpc")
                        .header("grpc-status", "14")
                        .body(tonic::body::Body::empty())
                        .unwrap());
                }
                let height = {
                    let mut next_tips = this.next_tips.lock().unwrap();
                    if next_tips.is_empty() {
                        this.tip
                    } else {
                        next_tips.remove(0)
                    }
                };
                if req.uri().path().ends_with("/GetLightdInfo") {
                    let height = {
                        let mut heights = this.info_heights.lock().unwrap();
                        if heights.is_empty() {
                            height
                        } else {
                            heights.remove(0)
                        }
                    };
                    let consensus_branch_id = u32::try_from(height)
                        .ok()
                        .filter(|&h| h > 0)
                        .map(|h| {
                            let branch = zcash_protocol::consensus::BranchId::for_height(
                                &WalletNetwork::Regtest,
                                zcash_protocol::consensus::BlockHeight::from_u32(h),
                            );
                            format!(
                                "{:08x}",
                                this.branch.lock().unwrap().unwrap_or(u32::from(branch))
                            )
                        })
                        .unwrap_or_default();
                    zcash_client_backend::proto::service::LightdInfo {
                        chain_name: "regtest".to_string(),
                        block_height: height,
                        consensus_branch_id,
                        ..Default::default()
                    }
                    .encode_to_vec()
                } else {
                    zcash_client_backend::proto::service::BlockId {
                        height,
                        hash: vec![1; 32],
                    }
                    .encode_to_vec()
                }
            } else {
                assert!(req.uri().path().ends_with("/SendTransaction"));
                this.calls.lock().unwrap().push("send");
                let body = req.into_body().collect().await.unwrap().to_bytes();
                let raw = zcash_client_backend::proto::service::RawTransaction::decode(&body[5..])
                    .unwrap();
                let mut submitted = this.submitted.lock().unwrap();
                let responses = this.responses.lock().unwrap();
                let response = *responses
                    .get(submitted.len())
                    .unwrap_or_else(|| responses.last().unwrap());
                submitted.push(raw.data);
                drop(submitted);
                drop(responses);
                if response == -1 {
                    return Ok(http::Response::builder()
                        .header("content-type", "application/grpc")
                        .header("grpc-status", "14")
                        .body(tonic::body::Body::empty())
                        .unwrap());
                }
                zcash_client_backend::proto::service::SendResponse {
                    error_code: response,
                    error_message: if response == 0 {
                        String::new()
                    } else {
                        "rejected".into()
                    },
                }
                .encode_to_vec()
            };
            let mut framed = vec![0];
            framed.extend_from_slice(&(message.len() as u32).to_be_bytes());
            framed.extend_from_slice(&message);
            let mut trailers = http::HeaderMap::new();
            trailers.insert("grpc-status", http::HeaderValue::from_static("0"));
            let frames = futures::stream::iter([
                Ok::<_, std::convert::Infallible>(hyper::body::Frame::data(bytes::Bytes::from(
                    framed,
                ))),
                Ok(hyper::body::Frame::trailers(trailers)),
            ]);
            Ok(http::Response::builder()
                .header("content-type", "application/grpc")
                .body(tonic::body::Body::new(http_body_util::StreamBody::new(
                    frames,
                )))
                .unwrap())
        })
    }
}

async fn server(
    tip: u64,
    response: i32,
) -> (
    String,
    Lightwalletd,
    tokio::task::JoinHandle<Result<(), tonic::transport::Error>>,
) {
    let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
    let url = format!("http://{}", listener.local_addr().unwrap());
    let service = Lightwalletd {
        tip,
        branch: Default::default(),
        info_heights: Default::default(),
        next_tips: Default::default(),
        probe_writer: Default::default(),
        block_submission: Default::default(),
        tip_unavailable: Default::default(),
        responses: Arc::new(Mutex::new(vec![response])),
        calls: Default::default(),
        submitted: Default::default(),
    };
    let incoming = futures::stream::unfold(listener, |listener| async {
        Some((listener.accept().await.map(|(socket, _)| socket), listener))
    });
    let handle = tokio::spawn(
        tonic::transport::Server::builder()
            .add_service(service.clone())
            .serve_with_incoming(incoming),
    );
    (url, service, handle)
}

#[tokio::test]
async fn exact_mined_batch_recovers_without_any_rpc_after_expiry() {
    let _policy = crate::network_privacy::test_route_policy::lock_route_policy();
    crate::network_privacy::disable_tor();
    let wallet = Wallet::new(true);
    for (i, signed) in wallet.signed.iter().enumerate() {
        wallet.store(i, Some(&signed.raw), Some(201));
    }
    let (url, service, handle) = server(1_000, 0).await;
    let result = wallet.recover(&url).await.unwrap();
    assert_eq!(
        (
            result.status.as_str(),
            result.broadcasted_count,
            result.total_count
        ),
        ("broadcasted", 2, 2)
    );
    assert_eq!(
        result.txids,
        wallet
            .signed
            .iter()
            .map(|s| s.tx.txid().to_string())
            .collect::<Vec<_>>()
            .join(",")
    );
    assert!(service.calls.lock().unwrap().is_empty());
    handle.abort();
}

#[tokio::test]
async fn missing_or_mismatching_mined_bytes_defer_without_rpc() {
    let _policy = crate::network_privacy::test_route_policy::lock_route_policy();
    crate::network_privacy::disable_tor();
    for evidence in [
        "missing",
        "malformed",
        "different-effects",
        "trailing-bytes",
    ] {
        let wallet = Wallet::new(false);
        let raw = match evidence {
            "missing" => None,
            "malformed" => Some(vec![0x42]),
            "different-effects" => Some(Signed::new(OutPoint::new([2; 32], 0), 1_000_000).raw),
            "trailing-bytes" => {
                let mut raw = wallet.signed[0].raw.clone();
                raw.push(0x42);
                Some(raw)
            }
            _ => unreachable!(),
        };
        wallet.store(0, raw.as_deref(), Some(201));
        wallet.checkpoint("uncertain-op", "swap_deposit");
        let (url, service, handle) = server(1_000, 0).await;
        let error = wallet
            .recover(&url)
            .await
            .err()
            .expect("mined bytes must defer");
        assert!(
            error.message.contains("stored mined transaction"),
            "{error}"
        );
        broadcast(
            &wallet.path,
            &url,
            WalletNetwork::Regtest,
            "uncertain-op",
            None,
            None,
        )
        .await
        .unwrap_err();
        let rows = list(&wallet.path, WalletNetwork::Regtest, None).unwrap();
        assert_eq!(rows[0].state, STATE_SIGNED_PENDING_BROADCAST);
        assert_eq!(rows[0].external_ref.as_deref(), Some("deposit-1"));
        assert!(service.calls.lock().unwrap().is_empty());
        // Enhancement can supply exact bytes on a later attempt.
        let conn = rusqlite::Connection::open(&wallet.path).unwrap();
        conn.execute("UPDATE transactions SET raw = ?1", [&wallet.signed[0].raw])
            .unwrap();
        let result = broadcast(
            &wallet.path,
            "http://127.0.0.1:1",
            WalletNetwork::Regtest,
            "uncertain-op",
            None,
            None,
        )
        .await
        .unwrap();
        assert_eq!(result.status, "broadcasted");
        assert!(result.requires_ack);
        handle.abort();
    }
}

#[tokio::test]
async fn rewound_mining_defers_only_while_recovery_evidence_is_pending() {
    let _policy = crate::network_privacy::test_route_policy::lock_route_policy();
    crate::network_privacy::disable_tor();
    for (start, end, priority, deferred) in [
        (200, 206, 20, true),
        (200, 206, 10, false),     // Already scanned.
        (1, 100, 20, false),       // Before the transaction was observed.
        (1_000, 1_001, 20, false), // After its expiry.
    ] {
        let wallet = Wallet::new(false);
        wallet.store(0, Some(&wallet.signed[0].raw), Some(201));
        wallet.checkpoint("rewound-op", "swap_deposit");
        let conn = rusqlite::Connection::open(&wallet.path).unwrap();
        conn.execute(
            "UPDATE transactions SET mined_height = NULL, expiry_height = ?1",
            [u32::from(wallet.signed[0].tx.expiry_height())],
        )
        .unwrap();
        conn.execute("DELETE FROM scan_queue", []).unwrap();
        conn.execute("INSERT INTO scan_queue (block_range_start, block_range_end, priority) VALUES (?1, ?2, ?3)",
            params![start, end, priority]).unwrap();
        let (url, service, handle) = server(1_000, 0).await;
        let result = broadcast(
            &wallet.path,
            &url,
            WalletNetwork::Regtest,
            "rewound-op",
            None,
            None,
        )
        .await;
        if deferred {
            let error = result.unwrap_err();
            assert!(
                error.message.contains("awaiting mined-state recovery"),
                "{error}"
            );
            assert!(service.calls.lock().unwrap().is_empty());
            let rows = list(&wallet.path, WalletNetwork::Regtest, None).unwrap();
            assert_eq!(rows[0].state, STATE_SIGNED_PENDING_BROADCAST);
            assert_eq!(rows[0].external_ref.as_deref(), Some("deposit-1"));
            // A restored mined height completes recovery offline.
            conn.execute("UPDATE transactions SET mined_height = 201", [])
                .unwrap();
            assert_eq!(
                broadcast(
                    &wallet.path,
                    "http://127.0.0.1:1",
                    WalletNetwork::Regtest,
                    "rewound-op",
                    None,
                    None
                )
                .await
                .unwrap()
                .status,
                "broadcasted"
            );
        } else {
            assert_eq!(result.unwrap().status, "expired");
            assert_eq!(*service.calls.lock().unwrap(), ["tip"]);
        }
        handle.abort();
    }
}

#[tokio::test]
async fn an_unobserved_transaction_still_expires_normally() {
    let _policy = crate::network_privacy::test_route_policy::lock_route_policy();
    crate::network_privacy::disable_tor();
    let wallet = Wallet::new(false);
    let (url, service, handle) = server(1_000, 0).await;
    let result = wallet.recover(&url).await.unwrap();
    assert_eq!(
        (result.status.as_str(), result.broadcasted_count),
        ("expired", 0)
    );
    assert_eq!(*service.calls.lock().unwrap(), ["tip"]);
    handle.abort();
}

#[cfg(feature = "bonsai-regtest")]
#[tokio::test]
async fn changed_branch_does_not_keep_expired_ledger_payments_pending() {
    use crate::wallet::{network, sync_engine::test_lwd::CapturingLwd};

    let _policy = crate::network_privacy::test_route_policy::lock_route_policy();
    crate::network_privacy::disable_tor();
    network::configure_regtest_nu6_3_activation_height(2).unwrap();
    network::configure_regtest_nu7_activation_height(2).unwrap();
    network::configure_bonsai(2, 5).unwrap();
    let branch = TransactionBranch::compatible_nu8(0x12345678).unwrap();
    for mined_funding in [false, true] {
        let wallet = Wallet::funded_on_branch(mined_funding, Some(branch));
        if mined_funding {
            wallet.store(0, Some(&wallet.signed[0].raw), Some(201));
        }
        wallet.checkpoint("changed", "send");
        let pending = CapturingLwd::start_for_bonsai(205).await;
        *pending.pq_branch.lock().unwrap() = branch.raw() + 1;
        let recover = |url| {
            broadcast(
                &wallet.path,
                url,
                WalletNetwork::Regtest,
                "changed",
                None,
                None,
            )
        };
        let mismatch = recover(&pending.url).await.unwrap();
        assert_eq!(mismatch.status, "pending_broadcast");
        assert!(!mismatch.requires_ack);
        assert_eq!(mismatch.txid.split(',').count(), wallet.signed.len());
        assert_eq!(pending.count("/SendTransaction"), 0);
        let operations = || list(&wallet.path, WalletNetwork::Regtest, None).unwrap();
        assert_eq!(operations()[0].state, STATE_SIGNED_PENDING_BROADCAST);
        assert_eq!(
            operations()[0].txid.as_deref(),
            Some(mismatch.txid.as_str())
        );

        let expiry = u32::from(wallet.signed[0].tx.expiry_height());
        let expired = CapturingLwd::start_for_bonsai(expiry.into()).await;
        *expired.pq_branch.lock().unwrap() = branch.raw() + 1;
        let result = recover(&expired.url).await.unwrap();
        assert_eq!(
            result.status,
            if mined_funding {
                "partial_broadcast"
            } else {
                "expired"
            }
        );
        assert_eq!(expired.count("/SendTransaction"), 0);
        assert_eq!(operations()[0].state, STATE_RESULT_PENDING_ACK);
        acknowledge(&wallet.path, WalletNetwork::Regtest, "changed").unwrap();
        assert!(operations().is_empty());
    }

    // A temporary mismatch must not consume the signature or require a new review.
    let wallet = Wallet::funded_on_branch(false, Some(branch));
    wallet.checkpoint("resume", "send");
    let server = CapturingLwd::start_for_bonsai(205).await;
    let retry = || {
        broadcast(
            &wallet.path,
            &server.url,
            WalletNetwork::Regtest,
            "resume",
            None,
            None,
        )
    };
    *server.pq_branch.lock().unwrap() = branch.raw() + 1;
    let pending = retry().await.unwrap();
    assert_eq!(pending.status, "pending_broadcast");
    assert_eq!(server.count("/SendTransaction"), 0);
    *server.pq_branch.lock().unwrap() = branch.raw();
    let sent = retry().await.unwrap();
    assert_eq!(sent.status, "broadcasted");
    assert_eq!(sent.txid, pending.txid);
    assert_eq!(server.count("/SendTransaction"), 1);
    assert!(list(&wallet.path, WalletNetwork::Regtest, None)
        .unwrap()
        .is_empty());
}

#[tokio::test]
async fn a_transaction_that_expires_while_waiting_to_submit_is_not_sent() {
    let _policy = crate::network_privacy::test_route_policy::lock_route_policy();
    crate::network_privacy::disable_tor();
    let wallet = Wallet::funded(false);
    let (url, service, handle) = server(1_000, 0).await;
    // The first check passes; the fresh tip read at submission is past expiry.
    *service.next_tips.lock().unwrap() = vec![205];
    let result = wallet.recover(&url).await.unwrap();
    assert_eq!(
        (result.status.as_str(), result.broadcasted_count),
        ("expired", 0)
    );
    assert_eq!(*service.calls.lock().unwrap(), ["tip", "tip"]);
    assert!(service.submitted.lock().unwrap().is_empty());
    handle.abort();
}

#[tokio::test]
async fn writer_contention_requires_a_new_submission_tip() {
    let _policy = crate::network_privacy::test_route_policy::lock_route_policy();
    crate::network_privacy::disable_tor();
    let wallet = Wallet::funded(false);
    let (url, service, handle) = server(1_000, 0).await;
    *service.next_tips.lock().unwrap() = vec![205, 205];
    *service.block_submission.lock().unwrap() =
        Some(rusqlite::Connection::open(&wallet.path).unwrap());
    let result = tokio::time::timeout(std::time::Duration::from_secs(5), wallet.recover(&url))
        .await
        .expect("wallet must refresh the tip after a busy writer")
        .unwrap();
    assert_eq!(result.status, "expired");
    assert_eq!(*service.calls.lock().unwrap(), ["tip", "tip", "tip"]);
    assert!(service.submitted.lock().unwrap().is_empty());
    handle.abort();
}

/// A block that lands after the input check but before submission could hold
/// a spend of the input, so the inputs are checked again at the tip read as
/// the request leaves. Nothing is sent, the signatures are kept, and they go
/// out once the spend search has seen the input at that block.
#[tokio::test]
async fn an_input_not_yet_seen_at_the_submission_tip_is_not_sent() {
    let _policy = crate::network_privacy::test_route_policy::lock_route_policy();
    crate::network_privacy::disable_tor();
    let wallet = Wallet::funded(false);
    let (url, service, handle) = server(206, 0).await;
    *service.next_tips.lock().unwrap() = vec![205];
    let Err(error) = wallet.recover(&url).await else {
        panic!("an input not seen at the submission tip must not be sent");
    };
    assert_eq!(error.code, Some(FailureCode::RetryAfterRecovery), "{error}");
    assert_eq!(*service.calls.lock().unwrap(), ["tip", "tip"]);
    assert!(service.submitted.lock().unwrap().is_empty());

    open_wallet_raw_conn_with_timeout(&wallet.path, WALLET_DB_BUSY_TIMEOUT)
        .unwrap()
        .execute(
            "UPDATE transparent_received_outputs SET max_observed_unspent_height = 206",
            [],
        )
        .unwrap();
    wallet.recover(&url).await.unwrap();
    assert_eq!(
        *service.submitted.lock().unwrap(),
        [wallet.signed[0].raw.clone()]
    );
    handle.abort();
}

/// Nothing was sent, so cancelling instead of retrying frees the input.
#[tokio::test]
async fn cancelling_after_an_unsent_refusal_frees_the_input() {
    let _policy = crate::network_privacy::test_route_policy::lock_route_policy();
    crate::network_privacy::disable_tor();
    let wallet = Wallet::funded(false);
    let proposal = SignedProposal::new(&wallet);
    let (url, service, handle) = server(206, 0).await;
    *service.next_tips.lock().unwrap() = vec![205];
    let Err(error) = proposal.recover_batch(&wallet, &url).await else {
        panic!("an input not seen at the submission tip must not be sent");
    };
    assert_eq!(error.code, Some(FailureCode::RetryAfterRecovery), "{error}");
    assert!(service.submitted.lock().unwrap().is_empty());
    proposal.assert_retained(&wallet, true);

    crate::wallet::sync::discard_proposal(proposal.id, &proposal.flow).unwrap();
    proposal.assert_retained(&wallet, false);
    handle.abort();
}

/// A second submission of a proposal whose first is still running must not
/// release the inputs the first is spending.
#[tokio::test]
async fn a_second_submission_leaves_the_first_ones_inputs_locked() {
    let _policy = crate::network_privacy::test_route_policy::lock_route_policy();
    crate::network_privacy::disable_tor();
    let wallet = Wallet::funded(false);
    let proposal = SignedProposal::new(&wallet);
    // Never answers, so the first submission stays open.
    let silent = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
    let silent_url = format!("http://{}", silent.local_addr().unwrap());
    let mut first = Box::pin(proposal.recover_batch(&wallet, &silent_url));
    let wait = std::time::Duration::from_millis(200);
    assert!(tokio::time::timeout(wait, &mut first).await.is_err());

    // The transaction has expired at this tip, which releases its inputs.
    let (url, service, handle) = server(1_000, 0).await;
    let Err(error) = proposal.recover_batch(&wallet, &url).await else {
        panic!("only one submission may own the proposal");
    };
    assert!(error.message.contains("already in progress"), "{error}");
    assert!(service.calls.lock().unwrap().is_empty());
    proposal.assert_retained(&wallet, true);

    drop(first);
    let result = proposal.recover_batch(&wallet, &url).await.unwrap();
    assert_eq!(result.status, "expired");
    proposal.assert_retained(&wallet, false);
    handle.abort();
}

#[tokio::test]
async fn partially_mined_batch_preserves_count_and_mined_row() {
    let _policy = crate::network_privacy::test_route_policy::lock_route_policy();
    crate::network_privacy::disable_tor();
    for (mined_index, tip, response, status, count) in [
        (0, 1_000, 0, "partial_broadcast", 1),
        (1, 1_000, 0, "partial_broadcast", 1),
        (0, 205, 0, "broadcasted", 2),
        (0, 205, 1, "partial_broadcast", 1),
        (0, 205, -1, "partial_broadcast", 1),
        (1, 205, 1, "partial_broadcast", 1),
        (1, 205, -1, "partial_broadcast", 1),
        (1, 205, 0, "broadcasted", 2),
    ] {
        let wallet = Wallet::funded(true);
        wallet.store(
            mined_index,
            Some(&wallet.signed[mined_index].raw),
            Some(201),
        );
        let (url, service, handle) = server(tip, response).await;
        let result = wallet.recover(&url).await.unwrap();
        assert_eq!(
            (
                result.status.as_str(),
                result.broadcasted_count,
                result.total_count
            ),
            (status, count, 2),
            "mined={mined_index}, response={response}"
        );
        let conn = rusqlite::Connection::open(&wallet.path).unwrap();
        let stored: (Vec<u8>, u32) = conn
            .query_row(
                "SELECT raw, mined_height FROM transactions WHERE txid=?1",
                [wallet.signed[mined_index].tx.txid().as_ref()],
                |r| Ok((r.get(0)?, r.get(1)?)),
            )
            .unwrap();
        assert_eq!(stored, (wallet.signed[mined_index].raw.clone(), 201));
        assert_eq!(
            *service.submitted.lock().unwrap(),
            if tip == 1_000 {
                vec![]
            } else {
                vec![wallet.signed[1 - mined_index].raw.clone()]
            }
        );
        handle.abort();
    }
}

#[tokio::test]
async fn partial_expiry_preserves_the_ledger_deposit_result_for_acknowledgement() {
    let _policy = crate::network_privacy::test_route_policy::lock_route_policy();
    crate::network_privacy::disable_tor();
    for kind in ["swap_deposit", "pay_deposit"] {
        let mut wallet = Wallet::new(true);
        use zcash_client_backend::wallet::{LockOwner, OutputRef};
        let owner = LockOwner::new([42; 32]);
        proposal_locks::persist(
            &wallet.path,
            owner,
            &[OutputRef::new(
                wallet.signed[0].tx.txid(),
                zcash_protocol::PoolType::TRANSPARENT,
                0,
            )],
            wallet.signed[0].tx.expiry_height(),
        )
        .unwrap();
        wallet.signed[0].proof =
            proposal_locks::bind_pczt(pczt::Pczt::parse(&wallet.signed[0].proof).unwrap(), owner)
                .serialize()
                .unwrap();
        wallet.store(0, Some(&wallet.signed[0].raw), Some(201));
        wallet.checkpoint("partial-op", kind);
        let (url, service, handle) = server(1_000, 0).await;
        let result = broadcast(
            &wallet.path,
            &url,
            WalletNetwork::Regtest,
            "partial-op",
            None,
            None,
        )
        .await
        .unwrap();
        assert_eq!(result.status, "partial_broadcast");
        assert!(result.requires_ack);
        let rows = list(&wallet.path, WalletNetwork::Regtest, None).unwrap();
        assert_eq!(rows[0].state, STATE_RESULT_PENDING_ACK);
        assert_eq!(rows[0].status.as_deref(), Some("partial_broadcast"));
        assert_eq!(rows[0].external_ref.as_deref(), Some("deposit-1"));
        assert!(rows[0]
            .txid
            .as_deref()
            .unwrap()
            .contains(&wallet.signed[0].tx.txid().to_string()));
        assert_eq!(*service.calls.lock().unwrap(), ["tip"]);
        let conn = rusqlite::Connection::open(&wallet.path).unwrap();
        let durable = || {
            conn.query_row("SELECT phase = 'signed' AND retain_until_expiry FROM vizor_send_proposal_locks WHERE owner = ?1", [owner.as_bytes().as_slice()], |r| r.get::<_, bool>(0)).unwrap()
        };
        assert!(durable());
        assert!(acknowledge(&wallet.path, WalletNetwork::Regtest, "missing-op").is_err());
        conn.execute_batch("CREATE TRIGGER refuse_release BEFORE UPDATE ON vizor_send_proposal_locks BEGIN SELECT RAISE(ABORT, 'release failed'); END;").unwrap();
        assert!(acknowledge(&wallet.path, WalletNetwork::Regtest, "partial-op").is_err());
        assert_eq!(
            list(&wallet.path, WalletNetwork::Regtest, None)
                .unwrap()
                .len(),
            1
        );
        assert!(durable());
        conn.execute_batch("DROP TRIGGER refuse_release;").unwrap();
        acknowledge(&wallet.path, WalletNetwork::Regtest, "partial-op").unwrap();
        assert!(list(&wallet.path, WalletNetwork::Regtest, None)
            .unwrap()
            .is_empty());
        let reservations: u32 = conn
            .query_row("SELECT COUNT(*) FROM vizor_send_proposal_locks", [], |r| {
                r.get(0)
            })
            .unwrap();
        assert_eq!(reservations, 0, "same-process reservation cleanup");
        handle.abort();
    }
}

#[tokio::test]
async fn uncertain_tex_payment_requires_storage_before_acknowledgement() {
    use secrecy::ExposeSecret;
    use transparent::{
        address::TransparentAddress,
        bundle::TxOut,
        keys::{AccountPrivKey, NonHardenedChildIndex, TransparentKeyScope},
    };
    use zcash_client_backend::{
        data_api::{OutputLockStore, WalletWrite},
        wallet::{LockOwner, OutputRef, WalletTransparentOutput},
    };
    use zcash_protocol::{consensus::BlockHeight, value::Zatoshis, PoolType};
    let _policy = crate::network_privacy::test_route_policy::lock_route_policy();
    crate::network_privacy::disable_tor();
    for kind in ["swap_deposit", "pay_deposit"] {
        for (storage_fails, response) in [(true, -1), (true, 1), (false, 1)] {
            let mut wallet = Wallet::new(true);
            let seed = secrecy::SecretVec::new(vec![1; 32]);
            let (uuid, _) = crate::wallet::keys::init_db_and_create_account(
                &wallet.path,
                WalletNetwork::Regtest,
                &seed,
                Some(1),
                "Ledger",
            )
            .unwrap();
            let account = crate::wallet::keys::parse_account_uuid(&uuid).unwrap();
            let key = AccountPrivKey::from_seed(
                &WalletNetwork::Regtest,
                seed.expose_secret(),
                zip32::AccountId::ZERO,
            )
            .unwrap()
            .derive_external_secret_key(NonHardenedChildIndex::from_index(0).unwrap())
            .unwrap();
            let address = TransparentAddress::from_pubkey(&key.public_key());
            wallet.signed[0] = Signed::with_key(OutPoint::new([1; 32], 0), 1_000_000, key);
            wallet.signed[1] = Signed::with_key(
                OutPoint::new(*wallet.signed[0].tx.txid().as_ref(), 0),
                990_000,
                key,
            );
            let owner = LockOwner::new([43; 32]);
            let output = OutputRef::new(
                zcash_primitives::transaction::TxId::from_bytes([1; 32]),
                PoolType::TRANSPARENT,
                0,
            );
            let expiry = wallet.signed[0].tx.expiry_height();
            let mut db = crate::wallet::db::open_wallet_db_with_timeout(
                &wallet.path,
                WalletNetwork::Regtest,
                WALLET_DB_BUSY_TIMEOUT,
            )
            .unwrap();
            db.update_chain_tip(BlockHeight::from_u32(200)).unwrap();
            db.put_received_transparent_utxo(
                &WalletTransparentOutput::from_parts(
                    OutPoint::new([1; 32], 0),
                    TxOut::new(Zatoshis::const_from_u64(1_000_000), address.script().into()),
                    Some(BlockHeight::from_u32(150)),
                    Some(account),
                    Some(TransparentKeyScope::EXTERNAL),
                    None,
                )
                .unwrap(),
            )
            .unwrap();
            db.lock_outputs(std::slice::from_ref(&output), owner, expiry)
                .unwrap();
            drop(db);
            proposal_locks::persist(&wallet.path, owner, &[output], expiry).unwrap();
            wallet.signed[0].proof = proposal_locks::bind_pczt(
                pczt::Pczt::parse(&wallet.signed[0].proof).unwrap(),
                owner,
            )
            .serialize()
            .unwrap();
            wallet.checkpoint("storage-op", kind);
            let conn = rusqlite::Connection::open(&wallet.path).unwrap();
            if storage_fails {
                conn.execute_batch("CREATE TRIGGER refuse_storage BEFORE INSERT ON transactions BEGIN SELECT RAISE(ABORT, 'forced wallet storage failure'); END;").unwrap();
            }
            let (url, service, handle) = server(200, 0).await;
            *service.responses.lock().unwrap() = vec![0, response];
            let result = broadcast(
                &wallet.path,
                &url,
                WalletNetwork::Regtest,
                "storage-op",
                None,
                None,
            )
            .await;
            // Each submission checks its own connection after the batch preflight.
            assert_eq!(
                *service.calls.lock().unwrap(),
                ["tip", "tip", "send", "tip", "send"]
            );
            if storage_fails {
                let failure = result.unwrap_err();
                assert_eq!(failure.code, Some(FailureCode::RetryAfterRecovery));
                assert!(failure.message.contains("forced wallet storage failure"));
                assert!(acknowledge(&wallet.path, WalletNetwork::Regtest, "storage-op").is_err());
                let queued = list(&wallet.path, WalletNetwork::Regtest, None).unwrap();
                assert_eq!(queued[0].state, STATE_SIGNED_PENDING_BROADCAST);
            } else {
                let result = result.unwrap();
                assert_eq!(result.status, "partial_broadcast");
                assert!(result.requires_ack);
                acknowledge(&wallet.path, WalletNetwork::Regtest, "storage-op").unwrap();
                assert!(list(&wallet.path, WalletNetwork::Regtest, None)
                    .unwrap()
                    .is_empty());
            }
            let parent_stored: bool = conn
                .query_row(
                    "SELECT EXISTS(SELECT 1 FROM transactions WHERE txid = ?1 AND raw IS NOT NULL)",
                    [wallet.signed[0].tx.txid().as_ref()],
                    |r| r.get(0),
                )
                .unwrap();
            assert_eq!(parent_stored, !storage_fails);
            let reservations: u32 = conn.query_row("SELECT COUNT(*) FROM vizor_send_proposal_locks WHERE retain_until_expiry = 1 AND phase = 'signed'", [], |r| r.get(0)).unwrap();
            let locked: bool = conn.query_row("SELECT EXISTS(SELECT 1 FROM transparent_received_outputs WHERE lock_owner = ?1)", [owner.as_bytes().as_slice()], |r| r.get(0)).unwrap();
            assert_eq!(reservations, u32::from(storage_fails));
            assert_eq!(
                locked, storage_fails,
                "unrecorded network spend must keep its real input locked"
            );
            handle.abort();
        }
    }
}

#[tokio::test]
async fn invalid_signed_effects_are_rejected_even_when_base_is_mined() {
    let wallet = Wallet::new(false);
    wallet.store(0, Some(&wallet.signed[0].raw), Some(201));
    let different = Signed::new(OutPoint::new([2; 32], 0), 1_000_000);
    let error = store_and_broadcast_signed_pczts(
        &wallet.path,
        "http://127.0.0.1:1",
        WalletNetwork::Regtest,
        &[wallet.signed[0].proof.clone()],
        &[different.signature],
        None,
        None,
    )
    .await
    .err()
    .expect("mismatched effects must fail");
    assert!(
        error.message.contains("transaction effects do not match"),
        "{error}"
    );
}

#[tokio::test]
async fn proposal_recovery_preserves_retry_capability_until_mined_evidence_returns() {
    let _policy = crate::network_privacy::test_route_policy::lock_route_policy();
    crate::network_privacy::disable_tor();
    for evidence in ["missing", "conflicting", "rescan"] {
        let wallet = Wallet::new(false);
        let raw = match evidence {
            "missing" => None,
            "conflicting" => Some(&b"conflicting"[..]),
            _ => Some(wallet.signed[0].raw.as_slice()),
        };
        wallet.store(0, raw, Some(201));
        let conn = rusqlite::Connection::open(&wallet.path).unwrap();
        if evidence == "rescan" {
            conn.execute(
                "UPDATE transactions SET mined_height = NULL, expiry_height = ?1",
                [u32::from(wallet.signed[0].tx.expiry_height())],
            )
            .unwrap();
            conn.execute_batch("DELETE FROM scan_queue; INSERT INTO scan_queue (block_range_start, block_range_end, priority) VALUES (200, 206, 20)").unwrap();
        }
        let proposal = SignedProposal::new(&wallet);
        let error = proposal
            .recover(&wallet, wallet.signed[0].signature.clone())
            .await
            .err()
            .expect("incomplete mined evidence must remain retryable");
        assert!(
            error.message.contains("retry after sync"),
            "{evidence}: {error}"
        );
        assert_eq!(error.code, Some(FailureCode::RetryAfterRecovery));
        proposal.assert_retained(&wallet, true);
        conn.execute(
            "UPDATE transactions SET raw = ?1, mined_height = 201",
            [&wallet.signed[0].raw],
        )
        .unwrap();
        let result = proposal
            .recover(&wallet, wallet.signed[0].signature.clone())
            .await
            .unwrap();
        assert_eq!(result.status, "broadcasted");
        assert_eq!((result.broadcasted_count, result.total_count), (1, 1));
        assert_eq!(result.txids, wallet.signed[0].tx.txid().to_string());
        proposal.assert_retained(&wallet, false);
    }
}

#[tokio::test]
async fn partially_mined_proposal_retains_retry_capability_on_rpc_failures() {
    let _policy = crate::network_privacy::test_route_policy::lock_route_policy();
    crate::network_privacy::disable_tor();
    for mined_index in [None, Some(0), Some(1)] {
        for failure in ["route", "tip"] {
            let wallet = Wallet::funded(true);
            if let Some(index) = mined_index {
                wallet.store(index, Some(&wallet.signed[index].raw), Some(201));
            }
            let proposal = SignedProposal::new(&wallet);
            let (url, service, handle) = server(205, 0).await;
            *service.tip_unavailable.lock().unwrap() = true;
            let closed = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
            let offline_url = format!("http://{}", closed.local_addr().unwrap());
            drop(closed);
            let error = proposal
                .recover_batch(
                    &wallet,
                    if failure == "route" {
                        &offline_url
                    } else {
                        &url
                    },
                )
                .await
                .err()
                .expect("RPC failure must remain an error");
            assert!(
                error.message.contains(if failure == "route" {
                    "Failed to open the broadcast route"
                } else {
                    "Failed to read the chain tip before broadcast"
                }),
                "{error}"
            );
            assert_eq!(
                *service.calls.lock().unwrap(),
                if failure == "tip" {
                    vec!["tip"]
                } else {
                    vec![]
                }
            );
            assert!(service.submitted.lock().unwrap().is_empty());
            assert_eq!(
                error.code == Some(FailureCode::RetryAfterRecovery),
                mined_index.is_some()
            );
            proposal.assert_retained(&wallet, mined_index.is_some());
            handle.abort();
            if let Some(index) = mined_index {
                let (url, service, handle) = server(205, 0).await;
                let result = proposal.recover_batch(&wallet, &url).await.unwrap();
                assert_eq!(result.status, "broadcasted");
                assert_eq!((result.broadcasted_count, result.total_count), (2, 2));
                assert_eq!(
                    *service.submitted.lock().unwrap(),
                    vec![wallet.signed[1 - index].raw.clone()]
                );
                let conn = rusqlite::Connection::open(&wallet.path).unwrap();
                let mined: (Vec<u8>, u32) = conn
                    .query_row(
                        "SELECT raw, mined_height FROM transactions WHERE txid = ?1",
                        [wallet.signed[index].tx.txid().as_ref()],
                        |r| Ok((r.get(0)?, r.get(1)?)),
                    )
                    .unwrap();
                assert_eq!(mined, (wallet.signed[index].raw.clone(), 201));
                proposal.assert_retained(&wallet, false);
                handle.abort();
            }
        }
    }
}

#[tokio::test]
async fn proposal_recovery_still_releases_invalid_signed_effects() {
    let wallet = Wallet::new(false);
    wallet.store(0, Some(&wallet.signed[0].raw), Some(201));
    let proposal = SignedProposal::new(&wallet);
    let different = Signed::new(OutPoint::new([2; 32], 0), 1_000_000);
    let error = proposal
        .recover(&wallet, different.signature)
        .await
        .err()
        .expect("mismatched effects must fail");
    assert!(
        error.message.contains("transaction effects do not match"),
        "{error}"
    );
    proposal.assert_retained(&wallet, false);
}

#[tokio::test]
async fn interrupted_outcome_write_recovers_in_a_fresh_offline_process() {
    use crate::wallet::db::open_wallet_db_with_timeout;
    use secrecy::ExposeSecret;
    use transparent::{
        address::TransparentAddress,
        bundle::TxOut,
        keys::{AccountPrivKey, NonHardenedChildIndex, TransparentKeyScope},
    };
    use zcash_client_backend::{
        data_api::{wallet::decrypt_and_store_transaction, WalletWrite},
        wallet::WalletTransparentOutput,
    };
    use zcash_protocol::{consensus::BlockHeight, value::Zatoshis};
    let _policy = crate::network_privacy::test_route_policy::lock_route_policy();
    crate::network_privacy::disable_tor();
    let mut wallet = Wallet::new(false);
    let seed = secrecy::SecretVec::new(vec![1; 32]);
    let (uuid, _) = crate::wallet::keys::init_db_and_create_account(
        &wallet.path,
        WalletNetwork::Regtest,
        &seed,
        Some(1),
        "Ledger",
    )
    .unwrap();
    let account = crate::wallet::keys::parse_account_uuid(&uuid).unwrap();
    let key = AccountPrivKey::from_seed(
        &WalletNetwork::Regtest,
        seed.expose_secret(),
        zip32::AccountId::ZERO,
    )
    .unwrap()
    .derive_external_secret_key(NonHardenedChildIndex::from_index(0).unwrap())
    .unwrap();
    let address = TransparentAddress::from_pubkey(&key.public_key());
    wallet.signed[0] = Signed::with_key(OutPoint::new([1; 32], 0), 1_000_000, key);
    let signed = &wallet.signed[0];
    let mut db =
        open_wallet_db_with_timeout(&wallet.path, WalletNetwork::Regtest, WALLET_DB_BUSY_TIMEOUT)
            .unwrap();
    db.update_chain_tip(BlockHeight::from_u32(200)).unwrap();
    db.put_received_transparent_utxo(
        &WalletTransparentOutput::from_parts(
            OutPoint::new([1; 32], 0),
            TxOut::new(Zatoshis::const_from_u64(1_000_000), address.script().into()),
            Some(BlockHeight::from_u32(150)),
            Some(account),
            Some(TransparentKeyScope::EXTERNAL),
            None,
        )
        .unwrap(),
    )
    .unwrap();
    drop(db);
    checkpoint(
        &wallet.path,
        WalletNetwork::Regtest,
        "restart-op",
        &uuid,
        "swap_deposit",
        Some("deposit-1"),
        &signed.proof,
        &signed.signature,
    )
    .unwrap();
    let conn = open_wallet_raw_conn_with_timeout(&wallet.path, WALLET_DB_BUSY_TIMEOUT).unwrap();
    conn.execute_batch("CREATE TRIGGER interrupt_outcome BEFORE UPDATE ON vizor_ledger_signed_operations WHEN NEW.state = 'result_pending_ack' BEGIN SELECT RAISE(ABORT, 'interrupted outcome write'); END").unwrap();
    let (url, service, handle) = server(200, 0).await;
    let error = broadcast(
        &wallet.path,
        &url,
        WalletNetwork::Regtest,
        "restart-op",
        None,
        None,
    )
    .await
    .unwrap_err();
    assert!(
        error.message.contains("interrupted outcome write"),
        "{error}"
    );
    assert_eq!(*service.submitted.lock().unwrap(), [signed.raw.clone()]);
    assert_eq!(
        list(&wallet.path, WalletNetwork::Regtest, None).unwrap()[0].state,
        STATE_SIGNED_PENDING_BROADCAST
    );
    let raw: Vec<u8> = conn
        .query_row(
            "SELECT raw FROM transactions WHERE txid=?1",
            [signed.tx.txid().as_ref()],
            |r| r.get(0),
        )
        .unwrap();
    assert_eq!(raw, signed.raw);
    assert_eq!(
        conn.query_row(
            "SELECT COUNT(*) FROM transparent_received_output_spends",
            [],
            |r| r.get::<_, u32>(0)
        )
        .unwrap(),
        1
    );
    conn.execute_batch("DROP TRIGGER interrupt_outcome")
        .unwrap();
    drop(conn);
    // Sync observes mining before startup can reconcile the pending outbox row.
    let mut db =
        open_wallet_db_with_timeout(&wallet.path, WalletNetwork::Regtest, WALLET_DB_BUSY_TIMEOUT)
            .unwrap();
    decrypt_and_store_transaction(
        &WalletNetwork::Regtest,
        &mut db,
        &signed.tx,
        Some(BlockHeight::from_u32(201)),
    )
    .unwrap();
    db.update_chain_tip(BlockHeight::from_u32(1_000)).unwrap();
    drop(db);
    for _ in 0..2 {
        let output = std::process::Command::new(std::env::current_exe().unwrap())
            .args([
                "--exact",
                "wallet::ledger::operations::mined_recovery_tests::offline_restart_child",
                "--nocapture",
            ])
            .env("VIZOR_MINED_RECOVERY_TEST_DB", &wallet.path)
            .output()
            .unwrap();
        assert!(
            output.status.success(),
            "{}\n{}",
            String::from_utf8_lossy(&output.stdout),
            String::from_utf8_lossy(&output.stderr)
        );
        let rows = list(&wallet.path, WalletNetwork::Regtest, None).unwrap();
        assert_eq!(rows[0].state, STATE_RESULT_PENDING_ACK);
        assert_eq!(rows[0].status.as_deref(), Some("broadcasted"));
        assert_eq!(
            rows[0].txid.as_deref(),
            Some(signed.tx.txid().to_string().as_str())
        );
        assert_eq!(rows[0].external_ref.as_deref(), Some("deposit-1"));
    }
    assert_eq!(*service.submitted.lock().unwrap(), [signed.raw.clone()]);
    acknowledge(&wallet.path, WalletNetwork::Regtest, "restart-op").unwrap();
    assert!(list(&wallet.path, WalletNetwork::Regtest, None)
        .unwrap()
        .is_empty());
    handle.abort();
}

#[tokio::test]
async fn offline_restart_child() {
    let Ok(path) = std::env::var("VIZOR_MINED_RECOVERY_TEST_DB") else {
        return;
    };
    crate::network_privacy::disable_tor();
    let rows = list(&path, WalletNetwork::Regtest, None).unwrap();
    if rows[0].state == STATE_RESULT_PENDING_ACK {
        assert_eq!(rows[0].status.as_deref(), Some("broadcasted"));
        assert_eq!(rows[0].external_ref.as_deref(), Some("deposit-1"));
        return;
    }
    let result = broadcast(
        &path,
        "http://127.0.0.1:1",
        WalletNetwork::Regtest,
        "restart-op",
        None,
        None,
    )
    .await
    .unwrap();
    assert_eq!(result.status, "broadcasted");
    assert!(result.requires_ack);
}

#[test]
fn legacy_shield_checkpoint_restores_reservation_before_balance_idempotently() {
    let wallet = Wallet::funded(false);
    wallet.checkpoint("legacy-shield", "shield");
    let conn = rusqlite::Connection::open(&wallet.path).unwrap();
    let original: (Vec<u8>, Vec<u8>) = conn
        .query_row(
            "SELECT proof_pczt, signature_pczt FROM vizor_ledger_signed_operations",
            [],
            |r| Ok((r.get(0)?, r.get(1)?)),
        )
        .unwrap();
    crate::wallet::keys::ensure_db_migrated_once(&wallet.path, WalletNetwork::Regtest).unwrap();
    recover_shield_reservations(&wallet.path, WalletNetwork::Regtest).unwrap();
    let owners: Vec<Vec<u8>> = conn
        .prepare("SELECT lock_owner FROM transparent_received_outputs WHERE lock_owner IS NOT NULL")
        .unwrap()
        .query_map([], |r| r.get(0))
        .unwrap()
        .collect::<Result<_, _>>()
        .unwrap();
    assert_eq!(owners.len(), 1);
    let reservation: (Vec<u8>, String, bool) = conn.query_row(
        "SELECT owner, phase, retain_until_expiry FROM vizor_send_proposal_locks WHERE operation_id = 'legacy-shield'", [],
        |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?)),
    ).unwrap();
    assert_eq!(reservation, (owners[0].clone(), "signed".into(), true));
    let after: (Vec<u8>, Vec<u8>) = conn
        .query_row(
            "SELECT proof_pczt, signature_pczt FROM vizor_ledger_signed_operations",
            [],
            |r| Ok((r.get(0)?, r.get(1)?)),
        )
        .unwrap();
    assert_eq!(after, original, "legacy signed payload must not change");
    conn.execute(
        "UPDATE vizor_send_proposal_locks SET session_id = zeroblob(16)",
        [],
    )
    .unwrap();
    proposal_locks::recover_before_balance(&wallet.path, WalletNetwork::Regtest).unwrap();
    let count: u32 = conn
        .query_row("SELECT COUNT(*) FROM vizor_send_proposal_locks", [], |r| {
            r.get(0)
        })
        .unwrap();
    assert_eq!(count, 1, "signed reservation must survive a new session");
    proposal_locks::release_operation(&conn, "legacy-shield").unwrap();
    proposal_locks::recover_before_balance(&wallet.path, WalletNetwork::Regtest).unwrap();
    let count: u32 = conn
        .query_row(
            "SELECT COUNT(*) FROM transparent_received_outputs WHERE lock_owner IS NOT NULL",
            [],
            |r| r.get(0),
        )
        .unwrap();
    assert_eq!(
        count, 0,
        "settled checkpoint releases only its own reservation"
    );
}

#[test]
fn legacy_shield_recovery_cannot_steal_foreign_reservations() {
    use zcash_client_backend::{
        data_api::OutputLockStore,
        wallet::{LockOwner, OutputRef},
    };
    use zcash_protocol::{consensus::BlockHeight, PoolType};
    let wallet = Wallet::funded(false);
    wallet.checkpoint("legacy-conflict", "shield");
    let owner = LockOwner::new([42; 32]);
    let mut db = crate::wallet::db::open_wallet_db_with_timeout(
        &wallet.path,
        WalletNetwork::Regtest,
        WALLET_DB_BUSY_TIMEOUT,
    )
    .unwrap();
    db.lock_outputs(
        &[OutputRef::new(
            zcash_primitives::transaction::TxId::from_bytes([1; 32]),
            PoolType::TRANSPARENT,
            0,
        )],
        owner,
        BlockHeight::from_u32(300),
    )
    .unwrap();
    drop(db);
    assert!(recover_shield_reservations(&wallet.path, WalletNetwork::Regtest).is_err());
    let conn = rusqlite::Connection::open(&wallet.path).unwrap();
    let actual: Vec<u8> = conn
        .query_row(
            "SELECT lock_owner FROM transparent_received_outputs",
            [],
            |r| r.get(0),
        )
        .unwrap();
    assert_eq!(actual, owner.as_bytes());
    let count: u32 = conn
        .query_row("SELECT COUNT(*) FROM vizor_send_proposal_locks", [], |r| {
            r.get(0)
        })
        .unwrap();
    assert_eq!(
        count, 0,
        "failed restoration must leave no partial metadata"
    );
}

#[test]
fn shield_checkpoint_atomically_promotes_process_owner_and_rejects_late_save() {
    let mut wallet = Wallet::funded(false);
    let proposal = SignedProposal::new(&wallet);
    let owner = crate::wallet::sync::PROPOSAL_STORE.lock().unwrap().locks[&proposal.id].owner;
    wallet.signed[0].proof =
        proposal_locks::bind_pczt(pczt::Pczt::parse(&wallet.signed[0].proof).unwrap(), owner)
            .serialize()
            .unwrap();
    wallet.checkpoint("shield-owner", "shield");
    crate::wallet::sync::discard_proposal(proposal.id, &proposal.flow).unwrap();
    let conn = rusqlite::Connection::open(&wallet.path).unwrap();
    let durable: bool = conn
        .query_row(
            "SELECT retain_until_expiry FROM vizor_send_proposal_locks",
            [],
            |r| r.get(0),
        )
        .unwrap();
    assert!(
        durable,
        "ordinary cancellation must preserve the signed outbox owner"
    );
    assert!(checkpoint_batch(
        &wallet.path,
        WalletNetwork::Regtest,
        "another-shield",
        "account-1",
        "shield",
        None,
        &[wallet.signed[0].proof.clone()],
        &[wallet.signed[0].signature.clone()],
    )
    .is_err());
    let count: u32 = conn
        .query_row(
            "SELECT COUNT(*) FROM vizor_ledger_signed_operations",
            [],
            |r| r.get(0),
        )
        .unwrap();
    assert_eq!(
        count, 1,
        "a refused ownership transfer must roll back its outbox insert"
    );
}

#[test]
fn shield_checkpoint_after_cancellation_cannot_recreate_reservation() {
    let mut wallet = Wallet::funded(false);
    let proposal = SignedProposal::new(&wallet);
    let owner = crate::wallet::sync::PROPOSAL_STORE.lock().unwrap().locks[&proposal.id].owner;
    wallet.signed[0].proof =
        proposal_locks::bind_pczt(pczt::Pczt::parse(&wallet.signed[0].proof).unwrap(), owner)
            .serialize()
            .unwrap();
    crate::wallet::sync::discard_proposal(proposal.id, &proposal.flow).unwrap();
    assert!(checkpoint_batch(
        &wallet.path,
        WalletNetwork::Regtest,
        "late-shield",
        "account-1",
        "shield",
        None,
        &[wallet.signed[0].proof.clone()],
        &[wallet.signed[0].signature.clone()],
    )
    .is_err());
    let conn = rusqlite::Connection::open(&wallet.path).unwrap();
    let count: u32 = conn
        .query_row(
            "SELECT COUNT(*) FROM vizor_ledger_signed_operations",
            [],
            |r| r.get(0),
        )
        .unwrap();
    assert_eq!(count, 0);
}

/// A Ledger checkpoint whose signed transaction spends a really locked input.
fn locked_transparent_checkpoint(
    operation_id: &str,
    kind: &str,
) -> (
    Wallet,
    zcash_client_backend::wallet::LockOwner,
    transparent::address::TransparentAddress,
) {
    use secrecy::ExposeSecret;
    use transparent::{
        address::TransparentAddress,
        bundle::TxOut,
        keys::{AccountPrivKey, NonHardenedChildIndex, TransparentKeyScope},
    };
    use zcash_client_backend::{
        data_api::{OutputLockStore, WalletWrite},
        wallet::{LockOwner, OutputRef, WalletTransparentOutput},
    };
    use zcash_protocol::{consensus::BlockHeight, value::Zatoshis, PoolType};
    let mut wallet = Wallet::new(false);
    let seed = secrecy::SecretVec::new(vec![1; 32]);
    let (uuid, _) = crate::wallet::keys::init_db_and_create_account(
        &wallet.path,
        WalletNetwork::Regtest,
        &seed,
        Some(1),
        "Ledger",
    )
    .unwrap();
    let account = crate::wallet::keys::parse_account_uuid(&uuid).unwrap();
    let key = AccountPrivKey::from_seed(
        &WalletNetwork::Regtest,
        seed.expose_secret(),
        zip32::AccountId::ZERO,
    )
    .unwrap()
    .derive_external_secret_key(NonHardenedChildIndex::from_index(0).unwrap())
    .unwrap();
    let address = TransparentAddress::from_pubkey(&key.public_key());
    wallet.signed[0] = Signed::with_key(OutPoint::new([1; 32], 0), 1_000_000, key);
    let owner = LockOwner::new([43; 32]);
    let output = OutputRef::new(
        zcash_primitives::transaction::TxId::from_bytes([1; 32]),
        PoolType::TRANSPARENT,
        0,
    );
    let expiry = wallet.signed[0].tx.expiry_height();
    let mut db = crate::wallet::db::open_wallet_db_with_timeout(
        &wallet.path,
        WalletNetwork::Regtest,
        WALLET_DB_BUSY_TIMEOUT,
    )
    .unwrap();
    db.update_chain_tip(BlockHeight::from_u32(200)).unwrap();
    db.put_received_transparent_utxo(
        &WalletTransparentOutput::from_parts(
            OutPoint::new([1; 32], 0),
            TxOut::new(Zatoshis::const_from_u64(1_000_000), address.script().into()),
            Some(BlockHeight::from_u32(150)),
            Some(account),
            Some(TransparentKeyScope::EXTERNAL),
            None,
        )
        .unwrap(),
    )
    .unwrap();
    db.lock_outputs(std::slice::from_ref(&output), owner, expiry)
        .unwrap();
    drop(db);
    proposal_locks::persist(&wallet.path, owner, &[output], expiry).unwrap();
    wallet.signed[0].proof =
        proposal_locks::bind_pczt(pczt::Pczt::parse(&wallet.signed[0].proof).unwrap(), owner)
            .serialize()
            .unwrap();
    wallet.checkpoint(operation_id, kind);
    (wallet, owner, address)
}

fn input_lock_held(wallet: &Wallet, owner: zcash_client_backend::wallet::LockOwner) -> bool {
    rusqlite::Connection::open(&wallet.path)
        .unwrap()
        .query_row(
            "SELECT EXISTS(SELECT 1 FROM transparent_received_outputs WHERE lock_owner = ?1)",
            [owner.as_bytes().as_slice()],
            |r| r.get(0),
        )
        .unwrap()
}

/// Whether the checkpoint's funding output can be spent by a transaction that
/// targets `target_height`.
fn funding_spendable_at(
    wallet: &Wallet,
    address: &transparent::address::TransparentAddress,
    target_height: u32,
) -> bool {
    use zcash_client_backend::data_api::{
        wallet::{
            input_selection::{LockFilter, LockedInputPolicy},
            ConfirmationsPolicy,
        },
        CoinbaseFilter, InputSource,
    };
    // This checks the spend's hold on the input, not observation freshness.
    let db = crate::wallet::db::open_wallet_db_with_timeout(
        &wallet.path,
        WalletNetwork::Regtest,
        WALLET_DB_BUSY_TIMEOUT,
    )
    .unwrap()
    .with_public_input_freshness(false);
    // The signed transaction pays the same address, so match the outpoint.
    let funding = OutPoint::new([1; 32], 0);
    db.get_spendable_transparent_outputs(
        address,
        zcash_protocol::consensus::BlockHeight::from_u32(target_height).into(),
        ConfirmationsPolicy::MIN,
        CoinbaseFilter::AllTransparentOutputs,
        LockFilter::Policy(&LockedInputPolicy::default()),
    )
    .unwrap()
    .iter()
    .any(|output| *output.outpoint() == funding)
}

/// A node that rejects a transaction it fully received can still relay it:
/// Zebra and Zakura re-queue rejected transactions for later blocks. The
/// outbox keeps it like an unknown result, and the wallet treats the input as
/// spent until the transaction expires.
#[tokio::test]
async fn rejection_after_full_submission_keeps_the_spend_until_expiry() {
    let _policy = crate::network_privacy::test_route_policy::lock_route_policy();
    crate::network_privacy::disable_tor();
    for kind in ["send", "swap_deposit", "pay_deposit", "shield"] {
        let (wallet, owner, address) = locked_transparent_checkpoint("rejected-op", kind);
        let expiry = u32::from(wallet.signed[0].tx.expiry_height());
        let (url, service, handle) = server(200, 18).await;
        let result = broadcast(
            &wallet.path,
            &url,
            WalletNetwork::Regtest,
            "rejected-op",
            None,
            None,
        )
        .await
        .unwrap();
        assert_eq!(result.status, "broadcast_unknown", "{kind}");
        assert!(result.requires_ack, "{kind}");
        assert!(
            result.notices.iter().any(|notice| notice
                .detail
                .as_deref()
                .is_some_and(|detail| detail.contains("code 18"))),
            "{kind}: {result:?}"
        );
        assert_eq!(
            *service.submitted.lock().unwrap(),
            [wallet.signed[0].raw.clone()],
            "{kind}"
        );
        let rows = list(&wallet.path, WalletNetwork::Regtest, None).unwrap();
        assert_eq!(rows.len(), 1, "{kind}");
        assert_eq!(rows[0].state, STATE_RESULT_PENDING_ACK, "{kind}");
        assert!(input_lock_held(&wallet, owner), "{kind}");
        let stored: Option<u32> = rusqlite::Connection::open(&wallet.path)
            .unwrap()
            .query_row(
                "SELECT mined_height FROM transactions WHERE txid = ?1",
                [wallet.signed[0].tx.txid().as_ref()],
                |r| r.get(0),
            )
            .unwrap();
        assert_eq!(stored, None, "{kind}: stored as unmined");
        // The stored spend holds the input while the transaction can be
        // mined, and gives it back after its expiry height.
        assert!(!funding_spendable_at(&wallet, &address, expiry), "{kind}");
        assert!(
            funding_spendable_at(&wallet, &address, expiry + 1),
            "{kind}"
        );
        handle.abort();
    }
}

#[tokio::test]
async fn ambiguous_tex_funding_keeps_the_signed_payment_for_sync() {
    let _policy = crate::network_privacy::test_route_policy::lock_route_policy();
    crate::network_privacy::disable_tor();
    for response in [18, -1] {
        let wallet = Wallet::funded(true);
        let proposal = SignedProposal::new(&wallet);
        let (url, service, handle) = server(205, response).await;
        let result = proposal.recover_batch(&wallet, &url).await.unwrap();
        assert_eq!(result.status, "broadcast_unknown");
        assert_eq!((result.broadcasted_count, result.total_count), (0, 2));
        assert_eq!(
            *service.submitted.lock().unwrap(),
            [wallet.signed[0].raw.clone()]
        );
        proposal.assert_retained(&wallet, false);
        drop(proposal);
        handle.abort();

        // Simulate sync observing the funding transaction after a restart.
        // Recovery must need neither the original proposal nor the signer.
        {
            let conn = rusqlite::Connection::open(&wallet.path).unwrap();
            for signed in &wallet.signed {
                let raw: Vec<u8> = conn
                    .query_row(
                        "SELECT raw FROM transactions WHERE txid=?1 AND mined_height IS NULL",
                        [signed.tx.txid().as_ref()],
                        |r| r.get(0),
                    )
                    .unwrap();
                assert_eq!(raw, signed.raw);
            }
            conn.execute(
                "UPDATE transactions SET mined_height=205 WHERE txid=?1",
                [wallet.signed[0].tx.txid().as_ref()],
            )
            .unwrap();
        }
        let (url, service, handle) = server(206, 0).await;
        let mut client = crate::wallet::sync_engine::open_isolated_lwd_channel(&url)
            .await
            .unwrap();
        crate::wallet::sync::resubmit_pending_transactions(
            WalletNetwork::Regtest,
            &wallet.path,
            &url,
            &mut client,
            206,
            &Default::default(),
            || false,
        )
        .await;
        assert_eq!(
            *service.submitted.lock().unwrap(),
            [wallet.signed[1].raw.clone()]
        );
        handle.abort();
    }
}

#[tokio::test]
async fn keystone_keeps_the_signed_tex_pair_when_both_storage_paths_fail() {
    let _policy = crate::network_privacy::test_route_policy::lock_route_policy();
    crate::network_privacy::disable_tor();
    let wallet = Wallet::funded(true);
    let proposal = SignedProposal::new(&wallet);
    let conn = rusqlite::Connection::open(&wallet.path).unwrap();
    conn.execute_batch(
        "CREATE TRIGGER refuse_storage BEFORE INSERT ON transactions
        BEGIN SELECT RAISE(ABORT, 'forced wallet storage failure'); END;",
    )
    .unwrap();
    let (url, service, handle) = server(205, 18).await;
    let failure = proposal
        .recover_batch(&wallet, &url)
        .await
        .err()
        .expect("storage failed");
    assert_eq!(failure.code, Some(FailureCode::RetryAfterRecovery));
    assert!(failure.message.contains("Do not send again"));
    proposal.assert_retained(&wallet, true);
    conn.execute_batch("DROP TRIGGER refuse_storage").unwrap();

    // A failed retry before the funding round is observed must not give up
    // the signed payment or unlock the original inputs.
    *service.tip_unavailable.lock().unwrap() = true;
    let offline = proposal
        .recover_batch(&wallet, &url)
        .await
        .err()
        .expect("tip unavailable");
    assert_eq!(offline.code, Some(FailureCode::RetryAfterRecovery));
    proposal.assert_retained(&wallet, true);
    *service.tip_unavailable.lock().unwrap() = false;
    *service.responses.lock().unwrap() = vec![0];
    wallet.store(0, Some(&wallet.signed[0].raw), Some(205));
    let result = proposal.recover_batch(&wallet, &url).await.unwrap();
    assert_eq!(result.status, "broadcasted");
    assert_eq!(
        *service.submitted.lock().unwrap(),
        [wallet.signed[0].raw.clone(), wallet.signed[1].raw.clone()]
    );
    proposal.assert_retained(&wallet, false);
    handle.abort();
}

#[tokio::test]
async fn ambiguous_tex_funding_keeps_the_checkpoint_if_payment_storage_fails() {
    let _policy = crate::network_privacy::test_route_policy::lock_route_policy();
    crate::network_privacy::disable_tor();
    for kind in ["send", "swap_deposit"] {
        let wallet = Wallet::funded(true);
        wallet.checkpoint("tex", kind);
        let conn = rusqlite::Connection::open(&wallet.path).unwrap();
        conn.execute_batch(&format!(
            "CREATE TRIGGER refuse_payment BEFORE INSERT ON transactions WHEN NEW.txid = X'{}'
         BEGIN SELECT RAISE(ABORT, 'forced payment storage failure'); END;",
            hex::encode(wallet.signed[1].tx.txid().as_ref())
        ))
        .unwrap();
        let (url, service, handle) = server(205, 18).await;
        let network = WalletNetwork::Regtest;
        let result = broadcast(&wallet.path, &url, network, "tex", None, None).await;
        if kind == "send" {
            let pending = result.unwrap();
            assert_eq!(pending.status, "broadcast_unknown");
            let queued = list(&wallet.path, network, None).unwrap();
            assert_eq!(queued[0].txid.as_deref(), Some(pending.txid.as_str()));
            assert!(!pending.requires_ack);
            assert!(result_reports_storage_failure(
                pending.message.as_deref(),
                &pending.notices
            ));
        } else {
            let failure = result.unwrap_err();
            assert_eq!(failure.code, Some(FailureCode::RetryAfterRecovery));
            assert!(failure.message.contains("Do not send again"));
        }
        assert!(acknowledge(&wallet.path, network, "tex").is_err());
        assert_eq!(
            list(&wallet.path, network, None).unwrap()[0].state,
            STATE_SIGNED_PENDING_BROADCAST
        );
        let stored: bool = conn
            .query_row(
                "SELECT EXISTS(SELECT 1 FROM transactions WHERE txid=?1)",
                [wallet.signed[0].tx.txid().as_ref()],
                |r| r.get(0),
            )
            .unwrap();
        assert!(
            !stored,
            "the funding insert must roll back with the payment"
        );
        conn.execute_batch("DROP TRIGGER refuse_payment").unwrap();
        wallet.store(0, Some(&wallet.signed[0].raw), Some(205));
        *service.responses.lock().unwrap() = vec![0];
        let result = broadcast(&wallet.path, &url, network, "tex", None, None)
            .await
            .unwrap();
        assert_eq!(result.status, "broadcasted");
        assert_eq!(
            *service.submitted.lock().unwrap(),
            [wallet.signed[0].raw.clone(), wallet.signed[1].raw.clone()]
        );
        handle.abort();
    }
}

#[cfg(feature = "bonsai-hardware")]
#[tokio::test]
async fn ledger_keeps_the_reviewed_recipient_when_a_block_arrives_during_signing() {
    check_reviewed_recipient(206).await;
}

#[cfg(feature = "bonsai-hardware")]
#[tokio::test]
async fn ledger_keeps_the_reviewed_recipient_when_sync_is_ahead_of_the_submission() {
    check_reviewed_recipient(204).await;
}

#[cfg(feature = "bonsai-hardware")]
async fn check_reviewed_recipient(server_height: u64) {
    use crate::wallet::{network, sync_engine::test_lwd::CapturingLwd};
    use zcash_address::{ToAddress, ZcashAddress};
    use zcash_client_backend::data_api::WalletRead;
    use zcash_protocol::consensus::Parameters;

    let _policy = crate::network_privacy::test_route_policy::lock_route_policy();
    crate::network_privacy::disable_tor();
    network::configure_regtest_nu6_3_activation_height(2).unwrap();
    network::configure_regtest_nu7_activation_height(2).unwrap();
    network::configure_bonsai(2, 5).unwrap();
    let network = WalletNetwork::Regtest;
    let branch = TransactionBranch::compatible_nu8(0x12345678).unwrap();
    let mut wallet = Wallet::funded_on_branch(false, Some(branch));
    let db = crate::wallet::db::open_wallet_db_with_timeout(
        &wallet.path,
        network,
        WALLET_DB_BUSY_TIMEOUT,
    )
    .unwrap();
    let account = db.get_account_ids().unwrap()[0];
    assert_eq!(db.chain_height().unwrap(), Some(205.into()));
    drop(db);

    // The SDK records the original TEX address only from the wallet's PCZT.
    // Scanning the raw transaction can recover just its ordinary P2PKH script.
    let signed = &mut wallet.signed[0];
    let address = signed.tx.transparent_bundle().unwrap().vout[0]
        .recipient_address()
        .unwrap();
    let transparent::address::TransparentAddress::PublicKeyHash(hash) = address else {
        panic!("expected a P2PKH recipient");
    };
    let recipient = ZcashAddress::from_tex(network.network_type(), hash).encode();
    let pczt = crate::wallet::sync::parse_payment_pczt(&signed.proof).unwrap();
    signed.proof = pczt::roles::updater::Updater::new(pczt)
        .update_global_with(|mut global| {
            // SDK ProposalInfo encodes the sending account and original target.
            global.set_proprietary(
                "zcash_client_backend:proposal_info".into(),
                postcard::to_allocvec(&(account, 200u32)).unwrap(),
            );
        })
        .update_transparent_with(|mut bundle| {
            bundle.update_output_with(0, |mut output| {
                output.set_user_address(recipient.clone());
                // The SDK encodes the external recipient variant as zero.
                output.set_proprietary("zcash_client_backend:output_info".into(), vec![0]);
                Ok(())
            })
        })
        .unwrap()
        .finish()
        .serialize()
        .unwrap();
    wallet.checkpoint("changed-tip", "send");
    // A new block requires fresh input evidence before submission. Keep
    // the original wallet tip so storage still sees the height mismatch.
    if server_height > 205 {
        open_wallet_raw_conn_with_timeout(&wallet.path, WALLET_DB_BUSY_TIMEOUT)
            .unwrap()
            .execute(
                "UPDATE transparent_received_outputs SET max_observed_unspent_height = ?1",
                [server_height],
            )
            .unwrap();
    }
    let server = CapturingLwd::start_for_bonsai(server_height).await;
    *server.pq_branch.lock().unwrap() = branch.raw();
    let result = broadcast(
        &wallet.path,
        &server.url,
        network,
        "changed-tip",
        None,
        None,
    )
    .await
    .unwrap();
    assert_eq!(result.status, "broadcasted");
    assert_eq!(server.count("/SendTransaction"), 1);
    let conn = open_wallet_raw_conn_with_timeout(&wallet.path, WALLET_DB_BUSY_TIMEOUT).unwrap();
    let saved: Option<String> = conn
        .query_row("SELECT to_address FROM sent_notes", [], |row| row.get(0))
        .optional()
        .unwrap()
        .flatten();
    assert_eq!(saved.as_deref(), Some(recipient.as_str()));
    // Replay after sync recorded only the ordinary receiver, both before
    // and after a block confirmed the transaction.
    let scanned = ZcashAddress::from_transparent_p2pkh(network.network_type(), hash).encode();
    for (operation, mined) in [("already-seen", false), ("already-mined", true)] {
        conn.execute("UPDATE sent_notes SET to_address=?1", [&scanned])
            .unwrap();
        if mined {
            conn.execute(
                "UPDATE transactions SET mined_height=201 WHERE txid=?1",
                [wallet.signed[0].tx.txid().as_ref()],
            )
            .unwrap();
        }
        wallet.checkpoint(operation, "send");
        let before = server.count("/SendTransaction");
        broadcast(&wallet.path, &server.url, network, operation, None, None)
            .await
            .unwrap();
        assert_eq!(
            server.count("/SendTransaction"),
            before + usize::from(!mined)
        );
        let restored: String = conn
            .query_row("SELECT to_address FROM sent_notes", [], |row| row.get(0))
            .unwrap();
        assert_eq!(restored, recipient);
    }
    let db = crate::wallet::db::open_wallet_db_with_timeout(
        &wallet.path,
        network,
        WALLET_DB_BUSY_TIMEOUT,
    )
    .unwrap();
    assert_eq!(
        db.chain_height().unwrap().map(u32::from),
        Some(205.max(server_height as u32))
    );
}

#[cfg(feature = "bonsai-regtest")]
#[tokio::test]
async fn ledger_retries_the_signed_tex_payment_when_the_storage_observation_goes_stale() {
    use crate::wallet::network;
    let _policy = crate::network_privacy::test_route_policy::lock_route_policy();
    crate::network_privacy::disable_tor();
    network::configure_regtest_nu6_3_activation_height(2).unwrap();
    network::configure_regtest_nu7_activation_height(2).unwrap();
    network::configure_bonsai(2, 5).unwrap();
    let network = WalletNetwork::Regtest;
    let branch = TransactionBranch::compatible_nu8(0x12345678).unwrap();
    let wallet = Wallet::funded_on_branch(true, Some(branch));
    wallet.checkpoint("tex", "send");
    let (url, service, handle) = server(205, 0).await;
    *service.branch.lock().unwrap() = Some(branch.raw());
    // Initial selection, funding selection and storage, then payment selection.
    // A new block arrives just before the payment's storage observation.
    *service.info_heights.lock().unwrap() = vec![205, 205, 205, 205, 206];
    let retry = || broadcast(&wallet.path, &url, network, "tex", None, None);
    let pending = retry().await.unwrap();
    assert_eq!(
        *service.submitted.lock().unwrap(),
        [wallet.signed[0].raw.clone()]
    );
    assert_eq!(pending.status, "pending_broadcast");
    assert!(!pending.requires_ack);
    assert_eq!(
        list(&wallet.path, network, None).unwrap()[0].state,
        STATE_SIGNED_PENDING_BROADCAST
    );

    let conn = rusqlite::Connection::open(&wallet.path).unwrap();
    assert_eq!(
        conn.execute(
            "UPDATE transactions SET mined_height=205 WHERE txid=?1 AND raw=?2",
            rusqlite::params![wallet.signed[0].tx.txid().as_ref(), &wallet.signed[0].raw],
        )
        .unwrap(),
        1
    );
    let result = retry().await.unwrap();
    assert_eq!(result.status, "broadcasted");
    assert_eq!(result.txid, pending.txid);
    assert_eq!(
        *service.submitted.lock().unwrap(),
        [wallet.signed[0].raw.clone(), wallet.signed[1].raw.clone()]
    );
    assert!(list(&wallet.path, network, None).unwrap().is_empty());
    handle.abort();
}

#[cfg(feature = "bonsai-regtest")]
#[tokio::test]
async fn ledger_acknowledgement_keeps_both_tex_rounds_on_a_compatible_branch() {
    use crate::wallet::{network, sync_engine::test_lwd::CapturingLwd};
    let _policy = crate::network_privacy::test_route_policy::lock_route_policy();
    crate::network_privacy::disable_tor();
    network::configure_regtest_nu6_3_activation_height(2).unwrap();
    network::configure_regtest_nu7_activation_height(2).unwrap();
    network::configure_bonsai(2, 5).unwrap();
    let branch = TransactionBranch::compatible_nu8(0x12345678).unwrap();
    let wallet = Wallet::funded_on_branch(true, Some(branch));
    wallet.checkpoint("tex", "send");
    let server = CapturingLwd::start_for_bonsai_rejecting_at_tip(205, [5; 32]).await;
    *server.pq_branch.lock().unwrap() = branch.raw();
    let network = WalletNetwork::Regtest;
    let result = broadcast(&wallet.path, &server.url, network, "tex", None, None)
        .await
        .unwrap();
    assert_eq!(result.status, "broadcast_unknown");
    assert_eq!(server.count("/SendTransaction"), 1);
    acknowledge(&wallet.path, network, "tex").unwrap();
    assert!(list(&wallet.path, network, None).unwrap().is_empty());
    let retry = CapturingLwd::start_for_bonsai(205).await;
    let mut client = crate::wallet::sync_engine::open_isolated_lwd_channel(&retry.url)
        .await
        .unwrap();
    for (id, count) in [(branch.raw() + 1, 0), (branch.raw(), 2)] {
        *retry.pq_branch.lock().unwrap() = id;
        crate::wallet::sync::resubmit_pending_transactions(
            network,
            &wallet.path,
            &retry.url,
            &mut client,
            205,
            &Default::default(),
            || false,
        )
        .await;
        assert_eq!(retry.count("/SendTransaction"), count);
    }
}

#[tokio::test]
async fn tex_rechecks_the_payment_route_after_funding_is_accepted() {
    let _policy = crate::network_privacy::test_route_policy::lock_route_policy();
    crate::network_privacy::disable_tor();
    crate::wallet::network::configure_regtest_nu6_3_activation_height(215).unwrap();

    // Both rounds were signed for NU6.2. The payment connection either targets
    // the first NU6.3 block or cannot establish a valid tip.
    for payment_tip in [214, 0] {
        let wallet = Wallet::funded(true);
        let proposal = SignedProposal::new(&wallet);
        let (url, service, handle) = server(payment_tip, 0).await;
        *service.next_tips.lock().unwrap() = vec![205, 205];
        *service.probe_writer.lock().unwrap() = Some(wallet.path.clone());
        let result = proposal.recover_batch(&wallet, &url).await.unwrap();
        assert_eq!(result.status, "partial_broadcast");
        assert_eq!((result.broadcasted_count, result.total_count), (1, 2));
        assert_eq!(
            *service.calls.lock().unwrap(),
            ["tip", "tip", "send", "tip"]
        );
        assert_eq!(
            *service.submitted.lock().unwrap(),
            [wallet.signed[0].raw.clone()]
        );
        let conn = rusqlite::Connection::open(&wallet.path).unwrap();
        for (index, signed) in wallet.signed.iter().enumerate() {
            let stored: bool = conn
                .query_row(
                    "SELECT EXISTS(SELECT 1 FROM transactions WHERE txid=?1 AND raw IS NOT NULL)",
                    [signed.tx.txid().as_ref()],
                    |r| r.get(0),
                )
                .unwrap();
            assert_eq!(
                stored,
                index == 0 || payment_tip == 0,
                "retain the payment for sync after a transient lookup failure"
            );
        }
        proposal.assert_retained(&wallet, false);
        handle.abort();
    }
}

/// A rejected TEX payment round can still be mined, like any rejected
/// transaction. It is stored with its funding round, so sync resubmits it
/// until it expires instead of dropping the payment.
#[tokio::test]
async fn rejected_payment_round_is_kept_with_its_funding_round() {
    let _policy = crate::network_privacy::test_route_policy::lock_route_policy();
    crate::network_privacy::disable_tor();
    let wallet = Wallet::funded(true);
    let proposal = SignedProposal::new(&wallet);
    let (url, service, handle) = server(205, 0).await;
    *service.responses.lock().unwrap() = vec![0, 18];
    let result = proposal.recover_batch(&wallet, &url).await.unwrap();
    assert_eq!(result.status, "partial_broadcast");
    assert_eq!((result.broadcasted_count, result.total_count), (1, 2));
    let message = result.message.as_deref().unwrap_or_default();
    assert!(message.contains("code 18"), "{message}");
    assert_eq!(
        *service.submitted.lock().unwrap(),
        [wallet.signed[0].raw.clone(), wallet.signed[1].raw.clone()]
    );
    let unmined: u32 = rusqlite::Connection::open(&wallet.path)
        .unwrap()
        .query_row(
            "SELECT COUNT(*) FROM transactions WHERE txid IN (?1, ?2) AND raw IS NOT NULL AND mined_height IS NULL",
            params![
                wallet.signed[0].tx.txid().as_ref(),
                wallet.signed[1].tx.txid().as_ref()
            ],
            |r| r.get(0),
        )
        .unwrap();
    assert_eq!(unmined, 2, "both rounds are stored for resubmission");
    proposal.assert_retained(&wallet, false);
    handle.abort();
}
