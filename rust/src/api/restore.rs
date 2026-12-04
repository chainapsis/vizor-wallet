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

/// What Dart can read about a running attempt.
pub struct RestoreDiscoveryStatus {
    /// Time left before the attempt reports a timeout.
    pub remaining_ms: u64,
    /// `None` until the wallet has been checked for this phrase's account 0.
    pub primary_account_already_exists: Option<bool>,
}

/// Runtime shutdown grace kept between the work deadline and the reported one.
const SHUTDOWN_RESERVE: Duration = Duration::from_secs(2);

#[flutter_rust_bridge::frb(ignore)]
pub(crate) struct DiscoveryControl {
    started: Instant,
    /// Milliseconds after `started`; a private lookup moves both later.
    deadline_ms: AtomicU64,
    overall_deadline_ms: AtomicU64,
    pub(crate) cancelled: AtomicBool,
    changed: tokio::sync::Notify,
    primary_account_already_exists: AtomicBool,
    primary_account_checked: AtomicBool,
    #[cfg(test)]
    rpc_timeout: Duration,
}

#[flutter_rust_bridge::frb(sync)]
pub fn begin_restore_discovery(tor: bool) -> u64 {
    let id = NEXT.fetch_add(1, Ordering::Relaxed);
    ATTEMPTS.lock().unwrap_or_else(|e| e.into_inner()).insert(
        id,
        // The work deadline leaves the bounded runtime's shutdown grace
        // inside the overall Dart/native budget, including stalled DNS workers.
        Arc::new(DiscoveryControl::new(
            Duration::from_secs(if tor { 60 } else { 30 }) - SHUTDOWN_RESERVE,
            Duration::from_secs(if tor { 60 } else { 30 }),
        )),
    );
    id
}

/// `None` once the attempt was cancelled or released.
#[flutter_rust_bridge::frb(sync)]
pub fn restore_discovery_status(attempt_id: u64) -> Option<RestoreDiscoveryStatus> {
    let control = ATTEMPTS
        .lock()
        .unwrap_or_else(|e| e.into_inner())
        .get(&attempt_id)
        .cloned()?;
    Some(RestoreDiscoveryStatus {
        remaining_ms: control
            .overall_deadline()
            .saturating_duration_since(Instant::now())
            .as_millis() as u64,
        primary_account_already_exists: control
            .primary_account_checked
            .load(Ordering::SeqCst)
            .then(|| {
                control
                    .primary_account_already_exists
                    .load(Ordering::SeqCst)
            }),
    })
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
    fn new(work: Duration, overall: Duration) -> Self {
        Self {
            started: Instant::now(),
            deadline_ms: AtomicU64::new(work.as_millis() as u64),
            overall_deadline_ms: AtomicU64::new(overall.as_millis() as u64),
            cancelled: AtomicBool::new(false),
            changed: tokio::sync::Notify::new(),
            primary_account_already_exists: AtomicBool::new(false),
            primary_account_checked: AtomicBool::new(false),
            #[cfg(test)]
            rpc_timeout: Duration::from_secs(20),
        }
    }
    #[cfg(test)]
    pub(crate) fn for_test(budget: Duration) -> Self {
        Self::new(budget, budget)
    }
    /// When the attempt's work stops.
    pub(crate) fn deadline(&self) -> Instant {
        self.started + Duration::from_millis(self.deadline_ms.load(Ordering::SeqCst))
    }
    /// When the attempt reports a timeout.
    fn overall_deadline(&self) -> Instant {
        self.started + Duration::from_millis(self.overall_deadline_ms.load(Ordering::SeqCst))
    }
    pub(crate) fn set_primary_account_already_exists(&self, exists: bool) {
        self.primary_account_already_exists
            .store(exists, Ordering::SeqCst);
        self.primary_account_checked.store(true, Ordering::SeqCst);
    }
    fn primary_account_already_exists(&self) -> bool {
        self.primary_account_already_exists.load(Ordering::SeqCst)
    }
    /// Gives a private lookup that is about to start `budget` of its own and
    /// returns when it must stop. The short attempt budget is sized for a
    /// connection that cannot be made; a private lookup that is downloading
    /// takes minutes on a slow route. An attempt is never shortened.
    pub(crate) fn extend_for_private_lookup(&self, budget: Duration) -> Instant {
        let lookup = self.started.elapsed() + budget;
        let work = lookup + crate::wallet::bounded_runtime::CANCEL_GRACE;
        self.deadline_ms
            .fetch_max(work.as_millis() as u64, Ordering::SeqCst);
        self.overall_deadline_ms.fetch_max(
            (work + SHUTDOWN_RESERVE).as_millis() as u64,
            Ordering::SeqCst,
        );
        self.started + lookup
    }
    pub(crate) fn stopped(&self) -> bool {
        self.cancelled.load(Ordering::SeqCst) || Instant::now() >= self.deadline()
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
        let rpc_deadline = rpc.then(|| {
            Instant::now() + {
                #[cfg(test)]
                {
                    self.rpc_timeout
                }
                #[cfg(not(test))]
                {
                    Duration::from_secs(20)
                }
            }
        });
        tokio::pin!(changed);
        tokio::pin!(future);
        loop {
            let work = self.deadline();
            let until = rpc_deadline.map_or(work, |rpc| rpc.min(work));
            tokio::select! {
                biased;
                _ = &mut changed => return Err(CANCELLED.into()),
                result = &mut future => return result,
                _ = tokio::time::sleep_until(tokio::time::Instant::from_std(until)) => {
                    let now = Instant::now();
                    let work_left = now < self.deadline();
                    if work_left && rpc_deadline.map_or(true, |rpc| now < rpc) {
                        // A private lookup moved the deadline while this waited.
                        continue;
                    }
                    return Err(if rpc && work_left { RPC_TIMED_OUT } else { TIMED_OUT }.to_string());
                }
            }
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
        while Instant::now() < control.overall_deadline()
            && !control.cancelled.load(Ordering::SeqCst)
        {
            std::thread::sleep(
                Duration::from_millis(5).min(
                    control
                        .overall_deadline()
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
            primary_account_already_exists: control.primary_account_already_exists(),
        },
        Err(error) => RestoreDiscoveryOutcome {
            discovery: None,
            primary_account_already_exists: control.primary_account_already_exists(),
            failure: Some(classify_failure(&error, &control)),
        },
    }
}

fn classify_failure(error: &str, control: &DiscoveryControl) -> RestoreDiscoveryFailure {
    if control.cancelled.load(Ordering::SeqCst) || error == CANCELLED {
        RestoreDiscoveryFailure::Cancelled
    } else if Instant::now() >= control.overall_deadline() {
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
        let control = Arc::new(DiscoveryControl::new(
            Duration::from_millis(40),
            Duration::from_millis(40),
        ));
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

    fn register(control: DiscoveryControl) -> (u64, Arc<DiscoveryControl>) {
        let id = NEXT.fetch_add(1, Ordering::Relaxed);
        let control = Arc::new(control);
        ATTEMPTS.lock().unwrap().insert(id, control.clone());
        (id, control)
    }

    #[tokio::test]
    async fn a_private_lookup_outlives_the_short_budget_and_still_cancels() {
        let (id, control) = register(DiscoveryControl::new(
            Duration::from_millis(40),
            Duration::from_millis(40),
        ));
        // The wait is armed against the short budget before the lookup starts.
        let waiting = control.clone();
        let slow = tokio::spawn(async move {
            waiting
                .run(
                    async {
                        tokio::time::sleep(Duration::from_millis(150)).await;
                        Ok(7)
                    },
                    false,
                )
                .await
        });
        tokio::time::sleep(Duration::from_millis(10)).await;
        let lookup = control.extend_for_private_lookup(Duration::from_millis(400));
        assert!(lookup > Instant::now() + Duration::from_millis(300));
        assert!(!control.stopped());
        assert_eq!(slow.await.unwrap(), Ok(7));
        assert!(restore_discovery_status(id).unwrap().remaining_ms > 100);

        let waiting = control.clone();
        let cancelled =
            tokio::spawn(async move { waiting.run::<()>(std::future::pending(), false).await });
        tokio::time::sleep(Duration::from_millis(10)).await;
        cancel_restore_discovery(id);
        assert_eq!(cancelled.await.unwrap().unwrap_err(), CANCELLED);
        assert!(restore_discovery_status(id).is_none());
    }

    #[tokio::test]
    async fn an_extended_attempt_times_out_at_its_new_deadline() {
        let (id, control) = register(DiscoveryControl::new(
            Duration::from_millis(40),
            Duration::from_millis(40),
        ));
        control.extend_for_private_lookup(Duration::from_millis(120));
        let start = Instant::now();
        assert_eq!(
            control
                .run::<()>(std::future::pending(), false)
                .await
                .unwrap_err(),
            TIMED_OUT
        );
        assert!(start.elapsed() >= Duration::from_millis(100));
        cancel_restore_discovery(id);
    }

    #[test]
    fn a_private_lookup_never_shortens_an_attempt() {
        let control = DiscoveryControl::new(Duration::from_secs(60), Duration::from_secs(62));
        let before = control.deadline();
        control.extend_for_private_lookup(Duration::ZERO);
        assert_eq!(control.deadline(), before);
    }

    #[test]
    fn status_reports_account_zero_only_once_checked() {
        let (id, control) = register(DiscoveryControl::new(
            Duration::from_secs(28),
            Duration::from_secs(30),
        ));
        let status = restore_discovery_status(id).unwrap();
        assert_eq!(status.primary_account_already_exists, None);
        assert!(status.remaining_ms > 29_000 && status.remaining_ms <= 30_000);
        control.set_primary_account_already_exists(true);
        assert_eq!(
            restore_discovery_status(id)
                .unwrap()
                .primary_account_already_exists,
            Some(true)
        );
        cancel_restore_discovery(id);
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
                rpc_timeout: Duration::from_millis(rpc_ms),
                ..DiscoveryControl::new(Duration::from_millis(ms), Duration::from_millis(ms))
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
        ATTEMPTS
            .lock()
            .unwrap()
            .get(&id)
            .unwrap()
            .deadline_ms
            .store(20, Ordering::SeqCst);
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
