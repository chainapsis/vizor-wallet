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
const RPC_TIMED_OUT: &str = "restore RPC timed out";
pub(crate) const CONNECTION_PREFIX: &str = "restore connection: ";
pub(crate) const BIRTHDAY_AFTER_TIP: &str = "restore birthday after tip";
pub(crate) fn connection_error(error: impl std::fmt::Display) -> String {
    format!("{CONNECTION_PREFIX}{error}")
}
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
    PrivateFailed,
    PrivateUnavailable,
    Local,
    Panic,
    BirthdayAfterTip,
}

pub struct RestoreDiscoveryOutcome {
    pub discovery: Option<SoftwareWalletImportDiscoveryResult>,
    pub failure: Option<RestoreDiscoveryFailure>,
    pub primary_account_already_exists: bool,
}

static NEXT: AtomicU64 = AtomicU64::new(1);
static ATTEMPTS: LazyLock<Mutex<HashMap<u64, Arc<DiscoveryControl>>>> =
    LazyLock::new(|| Mutex::new(HashMap::new()));

#[flutter_rust_bridge::frb(ignore)]
pub(crate) struct DiscoveryControl {
    pub(crate) deadline: Instant,
    overall_deadline: Instant,
    pub(crate) cancelled: AtomicBool,
    changed: tokio::sync::Notify,
    pub(crate) primary_account_already_exists: AtomicBool,
    #[cfg(test)]
    rpc_timeout: Duration,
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
            overall_deadline: Instant::now() + Duration::from_secs(if tor { 60 } else { 30 }),
            cancelled: AtomicBool::new(false),
            changed: tokio::sync::Notify::new(),
            primary_account_already_exists: AtomicBool::new(false),
            #[cfg(test)]
            rpc_timeout: Duration::from_secs(20),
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
            self.deadline.min(
                Instant::now() + {
                    #[cfg(test)]
                    {
                        self.rpc_timeout
                    }
                    #[cfg(not(test))]
                    {
                        Duration::from_secs(20)
                    }
                },
            )
        } else {
            self.deadline
        };
        tokio::select! {
            biased;
            _ = changed => Err(CANCELLED.into()),
            result = tokio::time::timeout_at(tokio::time::Instant::from_std(deadline), future) => result.map_err(|_| if rpc && Instant::now() < self.deadline { RPC_TIMED_OUT.to_string() } else { TIMED_OUT.to_string() })?,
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
            primary_account_already_exists: false,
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
    // The work deadline reserves runtime cleanup; only the whole attempt
    // expiring is presented as TimedOut. Cancellation still ends this wait.
    if result
        .as_ref()
        .err()
        .is_some_and(|error| error == TIMED_OUT)
    {
        while Instant::now() < control.overall_deadline && !control.cancelled.load(Ordering::SeqCst)
        {
            std::thread::sleep(
                Duration::from_millis(5).min(
                    control
                        .overall_deadline
                        .saturating_duration_since(Instant::now()),
                ),
            );
        }
    }
    // A Dart fallback reuses this token and its original deadline; Dart releases it.
    match result {
        Ok(discovery) => RestoreDiscoveryOutcome {
            discovery: Some(discovery),
            failure: None,
            primary_account_already_exists: control
                .primary_account_already_exists
                .load(Ordering::SeqCst),
        },
        Err(error) => RestoreDiscoveryOutcome {
            discovery: None,
            primary_account_already_exists: control
                .primary_account_already_exists
                .load(Ordering::SeqCst),
            failure: Some(classify_failure(&error, &control)),
        },
    }
}

fn classify_failure(error: &str, control: &DiscoveryControl) -> RestoreDiscoveryFailure {
    if control.cancelled.load(Ordering::SeqCst) || error == CANCELLED {
        RestoreDiscoveryFailure::Cancelled
    } else if Instant::now() >= control.overall_deadline {
        RestoreDiscoveryFailure::TimedOut
    } else if error == BIRTHDAY_AFTER_TIP {
        RestoreDiscoveryFailure::BirthdayAfterTip
    } else if error == super::wallet::SOFTWARE_ACCOUNT_DISCOVERY_UNAVAILABLE {
        RestoreDiscoveryFailure::PrivateUnavailable
    } else if error == super::wallet::SOFTWARE_ACCOUNT_DISCOVERY_PRIVATE_FAILED
        || error == super::wallet::SOFTWARE_ACCOUNT_DISCOVERY_PRIVATE_FAILED_IN_WALLET
    {
        RestoreDiscoveryFailure::PrivateFailed
    } else if error.starts_with("Rust panic:") {
        RestoreDiscoveryFailure::Panic
    } else if error == RPC_TIMED_OUT || error.starts_with(CONNECTION_PREFIX) {
        RestoreDiscoveryFailure::Connection
    } else {
        RestoreDiscoveryFailure::Local
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn only_transport_failures_are_connection_failures() {
        let id = begin_restore_discovery(false);
        let control = ATTEMPTS.lock().unwrap().get(&id).unwrap().clone();
        for (message, expected) in [
            (
                super::super::wallet::SOFTWARE_ACCOUNT_DISCOVERY_PRIVATE_FAILED,
                RestoreDiscoveryFailure::PrivateFailed,
            ),
            (
                super::super::wallet::SOFTWARE_ACCOUNT_DISCOVERY_UNAVAILABLE,
                RestoreDiscoveryFailure::PrivateUnavailable,
            ),
            ("database is locked", RestoreDiscoveryFailure::Local),
            ("Rust panic: fixture", RestoreDiscoveryFailure::Panic),
            (RPC_TIMED_OUT, RestoreDiscoveryFailure::Connection),
            (
                BIRTHDAY_AFTER_TIP,
                RestoreDiscoveryFailure::BirthdayAfterTip,
            ),
        ] {
            assert_eq!(classify_failure(message, &control), expected);
        }
        assert_eq!(
            classify_failure(&connection_error("connection refused"), &control),
            RestoreDiscoveryFailure::Connection
        );
        cancel_restore_discovery(id);
    }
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
    fn refused_regtest_is_typed_only_for_restore_with_either_private_preference() {
        let _route = crate::network_privacy::test_route_policy::lock_route_policy();
        let previous = super::super::sync::enhance_pir_enabled();
        for private in [false, true] {
            super::super::sync::set_enhance_pir_enabled(private);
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
            let legacy = super::super::wallet::discover_software_wallet_import_accounts(
                "abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon about".into(),
                String::new(), Some(1), "regtest".into(), "/nonexistent-restore-wallet".into(), format!("http://{addr}"), true,
            ).expect("the legacy API still returns an empty success on public connection failure");
            assert!(legacy.accounts.is_empty());
        }
        super::super::sync::set_enhance_pir_enabled(previous);
    }

    #[test]
    fn invalid_local_input_is_never_a_connection_failure() {
        let id = begin_restore_discovery(false);
        let result = discover_restore_accounts(
            id,
            "invalid mnemonic".into(),
            String::new(),
            Some(1),
            "regtest".into(),
            "/nonexistent-restore-wallet".into(),
            "http://127.0.0.1:1".into(),
            true,
        );
        cancel_restore_discovery(id);
        assert_eq!(result.failure, Some(RestoreDiscoveryFailure::Local));
    }

    #[tokio::test]
    async fn cancellation_and_absolute_deadline_drop_future() {
        let control = Arc::new(DiscoveryControl {
            deadline: Instant::now() + Duration::from_millis(40),
            overall_deadline: Instant::now() + Duration::from_millis(40),
            cancelled: AtomicBool::new(false),
            changed: tokio::sync::Notify::new(),
            primary_account_already_exists: AtomicBool::new(false),
            #[cfg(test)]
            rpc_timeout: Duration::from_secs(20),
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
    use http_body_util::{BodyExt, Full, StreamBody};
    use prost::Message;
    use std::convert::Infallible;
    use zcash_client_backend::proto::service::BlockId;
    const PHRASE: &str = "abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon about";

    fn attempt(ms: u64, rpc_ms: u64) -> u64 {
        let id = NEXT.fetch_add(1, Ordering::Relaxed);
        ATTEMPTS.lock().unwrap().insert(
            id,
            Arc::new(DiscoveryControl {
                deadline: Instant::now() + Duration::from_millis(ms),
                overall_deadline: Instant::now() + Duration::from_millis(ms),
                cancelled: AtomicBool::new(false),
                changed: tokio::sync::Notify::new(),
                primary_account_already_exists: AtomicBool::new(false),
                rpc_timeout: Duration::from_millis(rpc_ms),
            }),
        );
        id
    }
    fn frame(bytes: &[u8]) -> Bytes {
        let mut out = vec![0];
        out.extend_from_slice(&(bytes.len() as u32).to_be_bytes());
        out.extend_from_slice(bytes);
        Bytes::from(out)
    }
    // 0: unary body stall; 1: transparent stream stalls inside its first message;
    // 2: a declared 1 MiB unary message drips one byte/10 ms (never completes in this test);
    // 3: a complete unary message, followed by stalled trailers; 4: tip below birthday.
    async fn server(mode: u8) -> (String, tokio::task::JoinHandle<()>) {
        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let url = format!("http://{}", listener.local_addr().unwrap());
        let task = tokio::spawn(async move {
            let (socket, _) = listener.accept().await.unwrap();
            let service = hyper::service::service_fn(
                move |request: hyper::Request<hyper::body::Incoming>| async move {
                    let tip = request.uri().path().ends_with("GetLatestBlock");
                    let tip_frame = frame(
                        &BlockId {
                            height: if mode == 4 { 1 } else { 4_000_000 },
                            hash: vec![],
                        }
                        .encode_to_vec(),
                    );
                    let body = if (tip && mode == 1) || mode == 4 {
                        Full::new(tip_frame).map_err(|e| match e {}).boxed_unsync()
                    } else {
                        let chunks = futures::stream::unfold(0usize, move |n| {
                            let tip_frame = tip_frame.clone();
                            async move {
                                let data = match (mode, n) {
                                    (1, 0) => Bytes::from_static(&[0, 0, 0, 0, 100, 1]),
                                    (2, 0) => Bytes::from_static(&[0, 0, 16, 0, 0]),
                                    (2, _) => {
                                        tokio::time::sleep(Duration::from_millis(10)).await;
                                        Bytes::from_static(&[0])
                                    }
                                    (3, 0) => tip_frame,
                                    _ => std::future::pending().await,
                                };
                                Some((Ok::<_, Infallible>(http_body::Frame::data(data)), n + 1))
                            }
                        });
                        StreamBody::new(Box::pin(chunks)).boxed_unsync()
                    };
                    Ok::<_, Infallible>(
                        http::Response::builder()
                            .header("content-type", "application/grpc")
                            .header("grpc-status", "0")
                            .body(body)
                            .unwrap(),
                    )
                },
            );
            let _ = hyper::server::conn::http2::Builder::new(hyper_util::rt::TokioExecutor::new())
                .serve_connection(hyper_util::rt::TokioIo::new(socket), service)
                .await;
        });
        (url, task)
    }
    async fn discover(id: u64, url: String, height: u64) -> RestoreDiscoveryOutcome {
        tokio::task::spawn_blocking(move || {
            discover_restore_accounts(
                id,
                PHRASE.into(),
                String::new(),
                Some(height),
                "regtest".into(),
                "/nonexistent-restore-stall".into(),
                url,
                true,
            )
        })
        .await
        .unwrap()
    }
    #[tokio::test]
    async fn discovery_api_bounds_unary_stream_trailers_and_drip() {
        for mode in 0..=3 {
            let (url, task) = server(mode).await;
            let id = attempt(1000, 100);
            let start = Instant::now();
            let result = discover(id, url, 1).await;
            assert_eq!(
                result.failure,
                Some(RestoreDiscoveryFailure::Connection),
                "mode {mode}"
            );
            assert!(start.elapsed() < Duration::from_millis(900));
            cancel_restore_discovery(id);
            task.abort();
        }
    }
    #[tokio::test]
    async fn discovery_api_overall_timeout_cancel_and_future_birthday() {
        for cancel in [false, true] {
            let (url, task) = server(1).await;
            let id = attempt(150, 1000);
            if cancel {
                tokio::spawn(async move {
                    tokio::time::sleep(Duration::from_millis(50)).await;
                    cancel_restore_discovery(id);
                });
            }
            let result = discover(id, url, 1).await;
            assert_eq!(
                result.failure,
                Some(if cancel {
                    RestoreDiscoveryFailure::Cancelled
                } else {
                    RestoreDiscoveryFailure::TimedOut
                })
            );
            cancel_restore_discovery(id);
            task.abort();
        }
        let (url, task) = server(4).await;
        let id = attempt(1000, 500);
        assert_eq!(
            discover(id, url, 100).await.failure,
            Some(RestoreDiscoveryFailure::BirthdayAfterTip)
        );
        cancel_restore_discovery(id);
        task.abort();
    }
    #[tokio::test]
    async fn cleanup_reserve_does_not_report_timeout_before_the_whole_budget() {
        let (url, task) = server(1).await;
        let id = attempt(80, 1000);
        // Work stops first; the visible timeout belongs to the overall budget.
        let mut control = ATTEMPTS.lock().unwrap().remove(&id).unwrap();
        Arc::get_mut(&mut control).unwrap().deadline = Instant::now() + Duration::from_millis(20);
        ATTEMPTS.lock().unwrap().insert(id, control);
        let start = Instant::now();
        assert_eq!(
            discover(id, url, 1).await.failure,
            Some(RestoreDiscoveryFailure::TimedOut)
        );
        assert!(start.elapsed() >= Duration::from_millis(70));
        cancel_restore_discovery(id);
        task.abort();
    }
    #[tokio::test]
    async fn discovery_api_bounds_a_tls_handshake_that_never_answers() {
        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let addr = listener.local_addr().unwrap();
        let task = tokio::spawn(async move {
            let (_socket, _) = listener.accept().await.unwrap();
            std::future::pending::<()>().await;
        });
        let id = attempt(150, 1000);
        assert_eq!(
            discover(id, format!("https://{addr}"), 1).await.failure,
            Some(RestoreDiscoveryFailure::TimedOut)
        );
        cancel_restore_discovery(id);
        task.abort();
    }
}
