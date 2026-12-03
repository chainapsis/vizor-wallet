//! Offline restore metadata and attempt-scoped discovery budgets.
use super::wallet::SoftwareWalletImportDiscoveryResult;
use crate::wallet::block_times;
use std::{
    collections::HashMap,
    future::Future,
    sync::{
        atomic::{AtomicBool, AtomicU64, Ordering},
        Arc, LazyLock, Mutex,
    },
    time::{Duration, Instant},
};

/// Seven days of device clock skew at the deliberately conservative 20 s/block.
/// NU7 targets 25 s; 20 s leaves another 25% headroom for faster observed blocks.
const CLOCK_SKEW_BLOCKS: u64 = 7 * 24 * 60 * 60 / 20;
const TIMED_OUT: &str = "restore discovery timed out";
const CANCELLED: &str = "restore discovery cancelled";

pub struct RestoreBirthdayBounds {
    pub minimum_height: u64,
    pub minimum_time: u32,
    pub table_height: u64,
    pub table_time: u32,
    pub maximum_height: u64,
}

#[flutter_rust_bridge::frb(sync)]
pub fn restore_birthday_bounds(now_epoch_seconds: i64) -> RestoreBirthdayBounds {
    let last = block_times::last_table_point();
    let elapsed = now_epoch_seconds
        .saturating_sub(i64::from(last.time))
        .max(0) as u64;
    RestoreBirthdayBounds {
        minimum_height: 419_200,
        minimum_time: 1_540_779_337,
        table_height: last.height,
        table_time: last.time,
        maximum_height: last
            .height
            .saturating_add(elapsed.div_ceil(20))
            .saturating_add(CLOCK_SKEW_BLOCKS)
            .min(u32::MAX as u64),
    }
}

pub struct RestoreBirthdayEstimate {
    pub height: u64,
    pub table_limited: bool,
}

#[flutter_rust_bridge::frb(sync)]
pub fn estimate_mainnet_restore_birthday(target_epoch_seconds: i64) -> RestoreBirthdayEstimate {
    let (height, table_limited) =
        block_times::mainnet_restore_height_for_time(target_epoch_seconds);
    RestoreBirthdayEstimate {
        height,
        table_limited,
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum RestoreDiscoveryFailure {
    Connection,
    TimedOut,
    Cancelled,
}

pub struct RestoreDiscoveryOutcome {
    pub discovery: Option<SoftwareWalletImportDiscoveryResult>,
    pub failure: Option<RestoreDiscoveryFailure>,
}

static NEXT: AtomicU64 = AtomicU64::new(1);
static ATTEMPTS: LazyLock<Mutex<HashMap<u64, Arc<DiscoveryControl>>>> =
    LazyLock::new(|| Mutex::new(HashMap::new()));

#[flutter_rust_bridge::frb(ignore)]
pub(crate) struct DiscoveryControl {
    pub(crate) deadline: Instant,
    pub(crate) cancelled: AtomicBool,
    changed: tokio::sync::Notify,
}

#[flutter_rust_bridge::frb(sync)]
pub fn begin_restore_discovery(tor: bool) -> u64 {
    let id = NEXT.fetch_add(1, Ordering::Relaxed);
    ATTEMPTS.lock().unwrap_or_else(|e| e.into_inner()).insert(
        id,
        Arc::new(DiscoveryControl {
            // Reserve the bounded runtime's two-second shutdown grace inside
            // the overall Dart/native budget, including stalled DNS workers.
            deadline: Instant::now() + Duration::from_secs(if tor { 58 } else { 28 }),
            cancelled: AtomicBool::new(false),
            changed: tokio::sync::Notify::new(),
        }),
    );
    id
}

/// Also releases attempts that stopped during Dart endpoint preparation.
#[flutter_rust_bridge::frb(sync)]
pub fn cancel_restore_discovery(attempt_id: u64) {
    if let Some(control) = ATTEMPTS
        .lock()
        .unwrap_or_else(|e| e.into_inner())
        .remove(&attempt_id)
    {
        control.cancelled.store(true, Ordering::SeqCst);
        control.changed.notify_one();
    }
}

impl DiscoveryControl {
    pub(crate) fn stopped(&self) -> bool {
        self.cancelled.load(Ordering::SeqCst) || Instant::now() >= self.deadline
    }
    pub(crate) async fn run<T>(
        &self,
        future: impl Future<Output = Result<T, String>>,
        rpc: bool,
    ) -> Result<T, String> {
        let changed = self.changed.notified();
        if self.cancelled.load(Ordering::SeqCst) {
            return Err(CANCELLED.into());
        }
        let deadline = if rpc {
            self.deadline.min(Instant::now() + Duration::from_secs(20))
        } else {
            self.deadline
        };
        tokio::select! {
            biased;
            _ = changed => Err(CANCELLED.into()),
            result = tokio::time::timeout_at(tokio::time::Instant::from_std(deadline), future) => result.map_err(|_| TIMED_OUT.to_string())?,
        }
    }
}

pub fn discover_restore_accounts(
    attempt_id: u64,
    mnemonic: String,
    bip39_passphrase: String,
    birthday_height: Option<u64>,
    network: String,
    db_path: String,
    lightwalletd_url: String,
    is_first_wallet_account: bool,
) -> RestoreDiscoveryOutcome {
    let control = ATTEMPTS
        .lock()
        .unwrap_or_else(|e| e.into_inner())
        .get(&attempt_id)
        .cloned();
    let Some(control) = control else {
        return RestoreDiscoveryOutcome {
            discovery: None,
            failure: Some(RestoreDiscoveryFailure::Cancelled),
        };
    };
    let result = super::wallet::discover_software_wallet_import_accounts_inner(
        mnemonic,
        bip39_passphrase,
        birthday_height,
        network,
        db_path,
        lightwalletd_url,
        is_first_wallet_account,
        Some(control.clone()),
    );
    // A Dart fallback reuses this token and its original deadline; Dart releases it.
    match result {
        Ok(discovery) => RestoreDiscoveryOutcome {
            discovery: Some(discovery),
            failure: None,
        },
        Err(error) => RestoreDiscoveryOutcome {
            discovery: None,
            failure: Some(
                if control.cancelled.load(Ordering::SeqCst) || error == CANCELLED {
                    RestoreDiscoveryFailure::Cancelled
                } else if control.stopped() || error == TIMED_OUT {
                    RestoreDiscoveryFailure::TimedOut
                } else {
                    RestoreDiscoveryFailure::Connection
                },
            ),
        },
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn local_table_clamps_and_bounds_allow_clock_skew() {
        let last = block_times::last_table_point();
        for target in [
            0,
            1_540_779_337,
            i64::from(last.time) - 1,
            i64::from(last.time),
            i64::from(last.time) + 1,
            i64::MAX,
        ] {
            let estimate = estimate_mainnet_restore_birthday(target);
            assert!((419_200..=last.height).contains(&estimate.height));
            assert_eq!(estimate.table_limited, target > i64::from(last.time));
        }
        assert_eq!(
            restore_birthday_bounds(i64::from(last.time) - 1).maximum_height,
            last.height + CLOCK_SKEW_BLOCKS
        );
        assert_eq!(
            restore_birthday_bounds(i64::from(last.time) + 21).maximum_height,
            last.height + CLOCK_SKEW_BLOCKS + 2
        );
    }
    #[test]
    fn a_failed_public_discovery_is_not_an_empty_success() {
        let _route = crate::network_privacy::test_route_policy::lock_route_policy();
        let listener = std::net::TcpListener::bind("127.0.0.1:0").unwrap();
        let addr = listener.local_addr().unwrap();
        drop(listener);
        let id = begin_restore_discovery(false);
        let result = discover_restore_accounts(id,
            "abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon about".into(),
            String::new(), Some(1), "regtest".into(), "/nonexistent-restore-wallet".into(), format!("http://{addr}"), true);
        cancel_restore_discovery(id);
        assert!(result.discovery.is_none());
        assert_eq!(result.failure, Some(RestoreDiscoveryFailure::Connection));
    }

    #[tokio::test]
    async fn cancellation_and_absolute_deadline_drop_future() {
        let control = Arc::new(DiscoveryControl {
            deadline: Instant::now() + Duration::from_millis(40),
            cancelled: AtomicBool::new(false),
            changed: tokio::sync::Notify::new(),
        });
        let start = Instant::now();
        assert_eq!(
            control
                .run::<()>(std::future::pending(), false)
                .await
                .unwrap_err(),
            TIMED_OUT
        );
        assert!(start.elapsed() < Duration::from_millis(500));
        control.cancelled.store(true, Ordering::SeqCst);
        assert_eq!(
            control
                .run::<()>(std::future::pending(), false)
                .await
                .unwrap_err(),
            CANCELLED
        );
    }
}

#[cfg(test)]
mod localhost_tests {
    use super::*;
    use bytes::Bytes;
    use http_body_util::StreamBody;
    use std::convert::Infallible;
    use zcash_client_backend::proto::service::{
        compact_tx_streamer_client::CompactTxStreamerClient, ChainSpec,
        TransparentAddressBlockFilter,
    };

    fn control(ms: u64) -> DiscoveryControl {
        DiscoveryControl {
            deadline: Instant::now() + Duration::from_millis(ms),
            cancelled: AtomicBool::new(false),
            changed: tokio::sync::Notify::new(),
        }
    }

    // mode 0: headers then no body; 1: one message then no trailers;
    // 2: a byte every 10 ms, never a complete gRPC frame.
    async fn server(mode: u8) -> (String, tokio::task::JoinHandle<()>) {
        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let url = format!("http://{}", listener.local_addr().unwrap());
        let task = tokio::spawn(async move {
            let (socket, _) = listener.accept().await.unwrap();
            let service = hyper::service::service_fn(move |_| async move {
                let chunks = futures::stream::unfold(0usize, move |n| async move {
                    let data = match mode {
                        1 if n == 0 => Bytes::from_static(&[0, 0, 0, 0, 0]),
                        2 => {
                            tokio::time::sleep(Duration::from_millis(10)).await;
                            Bytes::from_static(&[0])
                        }
                        _ => std::future::pending().await,
                    };
                    Some((Ok::<_, Infallible>(http_body::Frame::data(data)), n + 1))
                });
                Ok::<_, Infallible>(
                    http::Response::builder()
                        .header("content-type", "application/grpc")
                        .body(StreamBody::new(Box::pin(chunks)))
                        .unwrap(),
                )
            });
            let _ = hyper::server::conn::http2::Builder::new(hyper_util::rt::TokioExecutor::new())
                .serve_connection(hyper_util::rt::TokioIo::new(socket), service)
                .await;
        });
        (url, task)
    }

    #[tokio::test]
    async fn unary_body_trailers_and_slow_drip_share_an_absolute_deadline() {
        for mode in 0..=2 {
            let (url, task) = server(mode).await;
            let control = control(150);
            let started = Instant::now();
            let result = control
                .run(
                    async {
                        let channel = tonic::transport::Endpoint::from_shared(url)
                            .unwrap()
                            .connect()
                            .await
                            .map_err(|e| e.to_string())?;
                        CompactTxStreamerClient::new(channel)
                            .get_latest_block(ChainSpec {})
                            .await
                            .map_err(|e| e.to_string())?;
                        Ok(())
                    },
                    true,
                )
                .await;
            assert_eq!(result.unwrap_err(), TIMED_OUT, "mode {mode}");
            assert!(started.elapsed() < Duration::from_millis(800));
            task.abort();
        }
    }

    #[tokio::test]
    async fn stream_mid_body_and_trailers_are_bounded_and_cancellable() {
        for cancel in [false, true] {
            let (url, task) = server(1).await;
            let control = Arc::new(control(200));
            if cancel {
                let signal = control.clone();
                tokio::spawn(async move {
                    tokio::time::sleep(Duration::from_millis(50)).await;
                    signal.cancelled.store(true, Ordering::SeqCst);
                    signal.changed.notify_one();
                });
            }
            let result = control
                .run(
                    async {
                        let channel = tonic::transport::Endpoint::from_shared(url)
                            .unwrap()
                            .connect()
                            .await
                            .map_err(|e| e.to_string())?;
                        let mut stream = CompactTxStreamerClient::new(channel)
                            .get_taddress_txids(TransparentAddressBlockFilter::default())
                            .await
                            .map_err(|e| e.to_string())?
                            .into_inner();
                        assert!(stream.message().await.map_err(|e| e.to_string())?.is_some());
                        stream.message().await.map_err(|e| e.to_string())?;
                        Ok(())
                    },
                    true,
                )
                .await;
            assert_eq!(
                result.unwrap_err(),
                if cancel { CANCELLED } else { TIMED_OUT }
            );
            task.abort();
        }
    }

    #[tokio::test]
    async fn tls_without_handshake_and_refused_connection_return_within_budget() {
        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let addr = listener.local_addr().unwrap();
        let task = tokio::spawn(async move {
            let (_socket, _) = listener.accept().await.unwrap();
            std::future::pending::<()>().await;
        });
        let result = control(150)
            .run(
                async {
                    crate::wallet::sync_engine::open_lwd_channel(&format!("https://{addr}"))
                        .await
                        .map_err(|e| e.to_string())?;
                    Ok(())
                },
                true,
            )
            .await;
        assert_eq!(result.unwrap_err(), TIMED_OUT);
        task.abort();
        let listener = std::net::TcpListener::bind("127.0.0.1:0").unwrap();
        let addr = listener.local_addr().unwrap();
        drop(listener);
        assert!(control(150)
            .run(
                async {
                    crate::wallet::sync_engine::open_lwd_channel(&format!("http://{addr}"))
                        .await
                        .map_err(|e| e.to_string())?;
                    Ok(())
                },
                true
            )
            .await
            .is_err());
    }
}
