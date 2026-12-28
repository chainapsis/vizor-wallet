//! Shared cancellation-aware HTTPS transport for Enhance PIR, Status PIR,
//! transparent PIR and txid display PIR.

mod cancellation;
mod enhance_pir;
mod pir_http;
mod recovery;
pub(crate) use recovery::RecoveryTransport;
mod status_pir;
#[cfg(test)]
mod tor_recovery_tests;

pub(super) use cancellation::cancelable;
pub(super) use enhance_pir::client_protocol_error;
#[cfg(test)]
pub(in crate::wallet::sync_engine) use pir_http::{response, ObservedRequest, RequestObserver};
pub(in crate::wallet::sync_engine) use pir_http::{Publication, RoutedExchange};
pub(crate) use status_pir::StatusPirTransport;

/// Test capture of the log records emitted on one thread.
#[cfg(test)]
pub(crate) mod test_log {
    use std::cell::RefCell;

    thread_local! {
        static LOG_LINES: RefCell<Option<Vec<(String, String)>>> = const { RefCell::new(None) };
    }

    /// Captures the log records emitted on the calling thread. Transports log
    /// where they block, on their caller's thread.
    struct ThreadLog;

    impl log::Log for ThreadLog {
        fn enabled(&self, _: &log::Metadata<'_>) -> bool {
            true
        }

        fn log(&self, record: &log::Record<'_>) {
            LOG_LINES.with(|lines| {
                if let Some(lines) = lines.borrow_mut().as_mut() {
                    lines.push((
                        record.target().to_owned(),
                        format!("{} {}", record.level(), record.args()),
                    ));
                }
            });
        }

        fn flush(&self) {}
    }

    /// Every record logged on this thread while `run` runs, with its target.
    pub(crate) fn log_lines(run: impl FnOnce()) -> Vec<(String, String)> {
        static LOGGER: ThreadLog = ThreadLog;
        static INSTALL: std::sync::Once = std::sync::Once::new();
        INSTALL.call_once(|| {
            log::set_logger(&LOGGER).expect("no other logger in the test binary");
            log::set_max_level(log::LevelFilter::Debug);
        });
        LOG_LINES.with(|lines| *lines.borrow_mut() = Some(Vec::new()));
        run();
        LOG_LINES.with(|lines| lines.borrow_mut().take().unwrap())
    }
}

use bytes::Bytes;
use http::{Method, Request, StatusCode};
use http_body_util::{BodyExt, Full};
use hyper::body::{Body, Incoming};
use hyper_rustls::HttpsConnectorBuilder;
use hyper_util::{client::legacy::Client, rt::TokioExecutor};
use std::{future::Future, time::Duration};
use zakura_pir_client::enhance::transport::{self, BoundedBody};
use zcash_client_backend::tor::{http::Retry, Error as TorError};

use super::super::{lwd::DirectRouteConnector, SyncError};
use crate::network_privacy::{tor_stream_open_recovery, TOR_STREAM_OPEN_RECOVERY_RETRIES};
use crate::wallet::pir_config::health::{Outcome, Scope};

pub(super) const HTTP_TIMEOUT: Duration = Duration::from_secs(120);
type DirectHttpsClient = Client<hyper_rustls::HttpsConnector<DirectRouteConnector>, Full<Bytes>>;

#[derive(Debug)]
pub(in crate::wallet::sync_engine) enum RoutedHttpError {
    Cancelled,
    HttpStatus(u16),
    Failed(SyncError),
}

impl RoutedHttpError {
    fn outcome(&self) -> Option<Outcome> {
        match self {
            Self::HttpStatus(409 | 410) | Self::Cancelled => None,
            e if e.is_server_outage() => Some(Outcome::Outage),
            // A redirect is refused at the original endpoint. Never follow it.
            Self::HttpStatus(300..=499) => Some(Outcome::Refused),
            _ => None,
        }
    }

    fn is_server_outage(&self) -> bool {
        match self {
            Self::HttpStatus(408 | 500..=599) => true,
            Self::Failed(SyncError::Network(message)) => {
                !message.contains("network privacy blocked") && !message.contains("route changed")
            }
            _ => false,
        }
    }

    /// Whether a private service refused the client's session as superseded (HTTP 409
    /// or 410), which a fresh session repairs.
    pub(in crate::wallet::sync_engine) fn is_session_conflict(&self) -> bool {
        matches!(self, Self::HttpStatus(409 | 410))
    }
}

impl From<SyncError> for RoutedHttpError {
    fn from(error: SyncError) -> Self {
        Self::Failed(error)
    }
}

/// One transport per `run`, reused by every request it makes.
///
/// The pooled client lives here rather than being built per request: a hyper
/// `Client` owns its connection pool, so a fresh one per call throws the
/// keep-alive connection away and makes a batch of packed rows pay a TCP and
/// TLS handshake for the initialization fetch and again for every query.
///
/// Scoping it to the transport rather than a process-wide cache keeps idle
/// connections from outliving the sync. That is belt and braces only:
/// `routed_request` re-checks the route per request, and `DirectRouteIo` polls
/// the route lease on every read and write, so a pooled connection stays
/// route-policed for its whole life.
pub(in crate::wallet::sync_engine) struct RoutedTransport<'a, F: ?Sized> {
    should_exit: &'a F,
    direct: DirectHttpsClient,
}

impl<'a, F: ?Sized> RoutedTransport<'a, F> {
    pub(in crate::wallet::sync_engine) fn new(should_exit: &'a F) -> Self {
        // Both rustls providers are compiled in, so none is the default until
        // one is installed. Lightwalletd channels install ring; a routed
        // request can be the process's first TLS use (private import
        // discovery sends lightwalletd nothing), so it installs it too.
        static RUSTLS_INIT: std::sync::Once = std::sync::Once::new();
        RUSTLS_INIT.call_once(|| {
            let _ = rustls::crypto::ring::default_provider().install_default();
        });
        let connector = HttpsConnectorBuilder::new()
            .with_webpki_roots()
            .https_only()
            .enable_http1()
            .wrap_connector(DirectRouteConnector::new());
        Self {
            should_exit,
            // Cheap: no connection is opened until the first request, and the
            // Tor route simply never uses it.
            direct: Client::builder(TokioExecutor::new()).build(connector),
        }
    }
}

/// Validated before route selection, so a plaintext endpoint is rejected on
/// every route rather than only the direct one. Tor conceals the client from
/// the service, but the exit-to-service hop is still the open network.
pub(super) fn secure_endpoint_uri(url: &str) -> Result<http::Uri, SyncError> {
    let uri = url
        .parse::<http::Uri>()
        .map_err(|error| SyncError::parse(format!("invalid private-service URL: {error}")))?;
    if uri.scheme_str() != Some("https") {
        return Err(SyncError::parse("private-service transport requires HTTPS"));
    }
    Ok(uri)
}

/// A single deadline covers route acquisition, headers, and body on both routes.
async fn routed_request(
    method: Method,
    url: &str,
    body: Vec<u8>,
    collector: BoundedBody,
    should_exit: &impl Fn() -> bool,
    direct: &DirectHttpsClient,
) -> Result<transport::ResponseBody, RoutedHttpError> {
    let mut health = RequestHealth::new(url);
    let request_guard = crate::wallet::pir_config::health::admit(url)
        .await
        .ok_or(RoutedHttpError::Cancelled)?;
    let result = receive_response(
        request_headers(
            method,
            url,
            body,
            should_exit,
            direct,
            HTTP_TIMEOUT,
            &mut health,
        ),
        collector,
        should_exit,
    )
    .await;
    if !request_guard.current() {
        return Err(RoutedHttpError::Cancelled);
    }
    health.report_failure(&result, should_exit);
    result
}

/// Capture the route generation before waiting. The total deadline includes
/// local Tor bootstrap, but only failures after dispatch count against a server.
struct RequestHealth {
    scope: Option<Scope>,
    dispatched: bool,
}

impl RequestHealth {
    fn new(url: &str) -> Self {
        Self {
            scope: Scope::capture(url),
            dispatched: false,
        }
    }

    fn report(&self, outcome: Outcome) {
        if let Some(scope) = self.scope.filter(|_| self.dispatched) {
            scope.report(outcome);
        }
    }

    fn report_failure<T>(
        &self,
        result: &Result<T, RoutedHttpError>,
        should_exit: &impl Fn() -> bool,
    ) {
        if let Err(error) = result {
            if let Some(outcome) = error.outcome() {
                if !should_exit() {
                    self.report(outcome);
                }
            }
        }
    }
}

/// Sends one request over the wallet's route and returns its response headers. Once
/// any Tor client is ready, the headers must arrive within `idle`.
async fn routed_response(
    method: Method,
    url: &str,
    body: Vec<u8>,
    should_exit: &impl Fn() -> bool,
    direct: &DirectHttpsClient,
    idle: Duration,
    health: &mut RequestHealth,
) -> Result<http::Response<Incoming>, RoutedHttpError> {
    let result = request_headers(method, url, body, should_exit, direct, idle, health).await;
    // Status and Transparent decode HTTP status codes themselves.
    health.report_failure(&result, should_exit);
    if let Ok(response) = &result {
        if let Some(outcome) = RoutedHttpError::HttpStatus(response.status().as_u16()).outcome() {
            if !should_exit() {
                health.report(outcome);
            }
        }
    }
    result
}

async fn request_headers(
    method: Method,
    url: &str,
    body: Vec<u8>,
    should_exit: &impl Fn() -> bool,
    direct: &DirectHttpsClient,
    idle: Duration,
    health: &mut RequestHealth,
) -> Result<http::Response<Incoming>, RoutedHttpError> {
    if should_exit() {
        return Err(RoutedHttpError::Cancelled);
    }
    let uri = secure_endpoint_uri(url)?;
    if crate::network_privacy::is_tor_desired() {
        let client = crate::network_privacy::tor_client_for_route(true, || should_exit())
            .await
            .map_err(|error| {
                if should_exit() {
                    RoutedHttpError::Cancelled
                } else {
                    RoutedHttpError::Failed(SyncError::net(format!(
                        "network privacy blocked private-service request: {error}"
                    )))
                }
            })?
            .ok_or_else(|| {
                RoutedHttpError::Failed(SyncError::net(
                    "Tor route changed before private-service request",
                ))
            })?;
        health.dispatched = true;
        return Ok(
            stall_bound(idle, tor_response(&client, method, uri, body, should_exit)).await??,
        );
    }

    let request = Request::builder()
        .method(method)
        .uri(uri)
        .header(http::header::CONTENT_TYPE, "application/octet-stream")
        .body(Full::new(Bytes::from(body)))
        .map_err(|error| SyncError::parse(format!("build private-service request: {error}")))?;
    health.dispatched = true;
    let response = stall_bound(idle, direct.request(request))
        .await?
        .map_err(|error| {
            SyncError::net(format!("private-service HTTPS request failed: {error}"))
        })?;
    Ok(response)
}

/// Returning [`Incoming`] exposes headers without polling the body, so a
/// malformed error body cannot erase its status. The caller still owns the
/// deadline, cancellation and routing.
async fn tor_response(
    client: &zcash_client_backend::tor::Client,
    method: Method,
    uri: http::Uri,
    body: Vec<u8>,
    should_exit: &impl Fn() -> bool,
) -> Result<http::Response<Incoming>, SyncError> {
    let retry_filter =
        |result: Result<StatusCode, &TorError>| stream_open_recovery(result, should_exit);
    match method {
        Method::GET => {
            client
                .http_get(
                    uri,
                    |builder| builder,
                    |incoming| async { Ok(incoming) },
                    TOR_STREAM_OPEN_RECOVERY_RETRIES,
                    retry_filter,
                )
                .await
        }
        Method::POST => {
            client
                .http_post(
                    uri,
                    |builder| {
                        builder.header(http::header::CONTENT_TYPE, "application/octet-stream")
                    },
                    Full::new(Bytes::from(body)),
                    |incoming| async { Ok(incoming) },
                    TOR_STREAM_OPEN_RECOVERY_RETRIES,
                    retry_filter,
                )
                .await
        }
        _ => unreachable!("private services use GET and POST only"),
    }
    .map_err(|error| SyncError::net(format!("private-service Tor request failed: {error}")))
}

/// Runs one phase of a request that must make progress within `idle`, so a stalled
/// request fails while one that is still arriving goes on.
async fn stall_bound<T>(idle: Duration, phase: impl Future<Output = T>) -> Result<T, SyncError> {
    tokio::time::timeout(idle, phase)
        .await
        .map_err(|_| SyncError::net("Private-service request stalled"))
}

/// [`tor_stream_open_recovery`], declined once the sync is stopping.
fn stream_open_recovery(
    result: Result<StatusCode, &TorError>,
    should_exit: &impl Fn() -> bool,
) -> Option<Retry> {
    if should_exit() {
        return None;
    }
    tor_stream_open_recovery(result)
}

/// Keep the deadline outside both phases; error bodies are never consumed.
pub(super) async fn receive_response<B, E>(
    headers: impl Future<Output = Result<http::Response<B>, E>>,
    collector: BoundedBody,
    should_exit: &impl Fn() -> bool,
) -> Result<transport::ResponseBody, RoutedHttpError>
where
    B: Body<Data = Bytes> + Unpin,
    B::Error: std::fmt::Display,
    E: Into<RoutedHttpError>,
{
    await_request_with_cancel(
        async {
            let response = headers.await.map_err(Into::into)?;
            collect_response(response, collector).await
        },
        should_exit,
        "Enhance PIR request timed out",
    )
    .await
}

async fn collect_response<B>(
    response: http::Response<B>,
    collector: BoundedBody,
) -> Result<transport::ResponseBody, RoutedHttpError>
where
    B: Body<Data = Bytes> + Unpin,
    B::Error: std::fmt::Display,
{
    if !response.status().is_success() {
        return Err(RoutedHttpError::HttpStatus(response.status().as_u16()));
    }
    Ok(read_body_limited(response.status(), response.into_body(), collector).await?)
}

pub(super) async fn await_request_with_cancel<T, E: Into<RoutedHttpError>>(
    request: impl Future<Output = Result<T, E>>,
    should_exit: &impl Fn() -> bool,
    timeout_message: &'static str,
) -> Result<T, RoutedHttpError> {
    await_request_within(HTTP_TIMEOUT, request, should_exit, timeout_message).await
}

/// Awaits `request` until it ends, `should_exit` does, or `limit` passes.
async fn await_request_within<T, E: Into<RoutedHttpError>>(
    limit: Duration,
    request: impl Future<Output = Result<T, E>>,
    should_exit: &impl Fn() -> bool,
    timeout_message: &'static str,
) -> Result<T, RoutedHttpError> {
    if should_exit() {
        return Err(RoutedHttpError::Cancelled);
    }
    tokio::pin!(request);
    tokio::select! {
        biased;
        _ = super::super::watch_for_exit(should_exit) => Err(RoutedHttpError::Cancelled),
        result = tokio::time::timeout(limit, &mut request) => {
            result
                .map_err(|_| RoutedHttpError::Failed(SyncError::net(timeout_message)))?
                .map_err(Into::into)
        }
    }
}

async fn read_body_limited<B>(
    status: StatusCode,
    mut body: B,
    mut bytes: BoundedBody,
) -> Result<transport::ResponseBody, SyncError>
where
    B: Body<Data = Bytes> + Unpin,
    B::Error: std::fmt::Display,
{
    debug_assert!(status.is_success());
    while let Some(frame) = body.frame().await {
        let frame = frame.map_err(|error| {
            SyncError::net(format!("read private-service response body: {error}"))
        })?;
        if let Some(data) = frame.data_ref() {
            bytes.extend(data).map_err(client_protocol_error)?;
        }
    }
    Ok(bytes.finish())
}

impl<F: Fn() -> bool> RoutedTransport<'_, F> {
    /// Bounded bytes for protocols that supply their own decoding and limits, as
    /// [`receive_bytes`] reads them.
    pub(in crate::wallet::sync_engine) async fn bytes(
        &self,
        method: Method,
        url: &str,
        body: Vec<u8>,
        limit: usize,
        idle: Duration,
        total: Duration,
    ) -> Result<Vec<u8>, RoutedHttpError> {
        let mut health = RequestHealth::new(url);
        let request_guard = crate::wallet::pir_config::health::admit(url)
            .await
            .ok_or(RoutedHttpError::Cancelled)?;
        let result = receive_bytes(
            request_headers(
                method,
                url,
                body,
                self.should_exit,
                &self.direct,
                idle,
                &mut health,
            ),
            limit,
            idle,
            total,
            self.should_exit,
        )
        .await;
        if !request_guard.current() {
            return Err(RoutedHttpError::Cancelled);
        }
        health.report_failure(&result, self.should_exit);
        result
    }
}

/// The body of the response `headers` resolves to, at most `limit` bytes. The headers
/// and then each part of the body must arrive within `idle`, so a stalled request fails
/// early, while one that keeps arriving goes on until `total`.
async fn receive_bytes<B>(
    headers: impl Future<Output = Result<http::Response<B>, RoutedHttpError>>,
    limit: usize,
    idle: Duration,
    total: Duration,
    should_exit: &impl Fn() -> bool,
) -> Result<Vec<u8>, RoutedHttpError>
where
    B: Body<Data = Bytes> + Unpin,
    B::Error: std::fmt::Display,
{
    await_request_within(
        total,
        async { collect_bytes(headers.await?, limit, idle).await },
        should_exit,
        "Private-service request timed out",
    )
    .await
}

/// The error [`collect_bytes`] refuses a body longer than its limit with.
pub(in crate::wallet::sync_engine) const BODY_OVER_LIMIT: &str =
    "Private-service body exceeds limit";

/// The body of a successful response, refusing one longer than `limit` bytes with a
/// `SyncError::Parse` of [`BODY_OVER_LIMIT`], or one whose next part takes longer than
/// `idle` to arrive.
async fn collect_bytes<B>(
    response: http::Response<B>,
    limit: usize,
    idle: Duration,
) -> Result<Vec<u8>, RoutedHttpError>
where
    B: Body<Data = Bytes> + Unpin,
    B::Error: std::fmt::Display,
{
    if !response.status().is_success() {
        return Err(RoutedHttpError::HttpStatus(response.status().as_u16()));
    }
    let mut incoming = response.into_body();
    let mut bytes = Vec::new();
    while let Some(frame) = stall_bound(idle, incoming.frame()).await? {
        let frame = frame.map_err(|_| SyncError::net("Read private-service body failed"))?;
        if let Some(data) = frame.data_ref() {
            if data.len() > limit.saturating_sub(bytes.len()) {
                return Err(SyncError::parse(BODY_OVER_LIMIT).into());
            }
            bytes.extend_from_slice(data);
        }
    }
    Ok(bytes)
}

#[cfg(test)]
mod byte_tests {
    use super::*;

    #[test]
    fn only_service_failures_count_for_server_selection() {
        use RoutedHttpError::*;
        assert!(Failed(SyncError::net("Private-service request timed out")).is_server_outage());
        assert!(HttpStatus(503).is_server_outage());
        use crate::wallet::pir_config::health::Outcome;
        for status in [300, 301, 302, 303, 307, 308, 399, 429] {
            assert_eq!(HttpStatus(status).outcome(), Some(Outcome::Refused));
        }
        assert_eq!(HttpStatus(200).outcome(), None);
        assert_eq!(HttpStatus(410).outcome(), None);
        assert_eq!(Failed(SyncError::parse(BODY_OVER_LIMIT)).outcome(), None);
        assert_eq!(HttpStatus(408).outcome(), Some(Outcome::Outage));
        assert_eq!(HttpStatus(409).outcome(), None);
        for error in [
            Cancelled,
            HttpStatus(409),
            HttpStatus(410),
            Failed(SyncError::net(
                "Tor route changed before private-service request",
            )),
            Failed(SyncError::net(
                "network privacy blocked private-service request",
            )),
        ] {
            assert!(!error.is_server_outage());
        }
    }

    #[tokio::test]
    async fn body_limits_and_http_status_survive_collection() {
        let response = || http::Response::new(Full::new(Bytes::from_static(b"1234")));
        let idle = Duration::from_secs(1);
        assert_eq!(collect_bytes(response(), 4, idle).await.unwrap(), b"1234");
        assert!(matches!(
            collect_bytes(response(), 3, idle).await,
            Err(RoutedHttpError::Failed(_))
        ));
        let mut conflict = response();
        *conflict.status_mut() = StatusCode::CONFLICT;
        assert!(matches!(
            collect_bytes(conflict, 0, idle).await,
            Err(RoutedHttpError::HttpStatus(409))
        ));
    }
    /// Through the receiver's request wrapper, a body whose parts keep arriving is read
    /// past the two-minute timeout other requests have, while one that stops arriving
    /// fails once the inactivity bound passes, and one still arriving at the total cap
    /// fails then.
    #[tokio::test(start_paused = true)]
    async fn a_body_still_arriving_outlasts_two_minutes_and_a_stalled_one_fails() {
        use futures::StreamExt as _;
        let response = |gaps: Vec<u64>| async move {
            let frames = futures::stream::iter(gaps).then(|gap| async move {
                tokio::time::sleep(Duration::from_secs(gap)).await;
                Ok::<_, std::convert::Infallible>(hyper::body::Frame::data(Bytes::from_static(
                    b"x",
                )))
            });
            Ok(http::Response::new(http_body_util::StreamBody::new(
                Box::pin(frames),
            )))
        };
        let (idle, total) = (Duration::from_secs(30), Duration::from_secs(600));
        let active = || false;
        let started = tokio::time::Instant::now();
        let slow = receive_bytes(response(vec![20; 7]), 64, idle, total, &active)
            .await
            .unwrap();
        assert_eq!(slow.len(), 7);
        assert!(started.elapsed() >= Duration::from_secs(140));

        let started = tokio::time::Instant::now();
        let stalled = receive_bytes(response(vec![10, 60]), 64, idle, total, &active).await;
        assert!(matches!(stalled, Err(RoutedHttpError::Failed(_))));
        assert_eq!(started.elapsed(), Duration::from_secs(40), "at the bound");

        let endless = receive_bytes(response(vec![20; 40]), 64, idle, total, &active).await;
        assert!(matches!(endless, Err(RoutedHttpError::Failed(_))));
    }

    #[tokio::test]
    async fn unavailable_tor_never_opens_a_direct_socket_and_cancel_stops_requests() {
        let _guard = crate::network_privacy::test_route_policy::lock_route_policy();
        let _ = rustls::crypto::ring::default_provider().install_default();
        crate::network_privacy::begin_tor_enable();
        crate::network_privacy::fail_tor_enable();
        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let url = format!(
            "https://{}/v1/receiver/init",
            listener.local_addr().unwrap()
        );
        let active = || false;
        let route = RoutedTransport::new(&active);
        let idle = HTTP_TIMEOUT;
        let result = route
            .bytes(Method::GET, &url, vec![], 1024, idle, idle)
            .await;
        assert!(matches!(result, Err(RoutedHttpError::Failed(_))));
        assert!(
            tokio::time::timeout(Duration::from_millis(30), listener.accept())
                .await
                .is_err()
        );
        assert!(route
            .bytes(Method::GET, "http://127.0.0.1/", vec![], 1024, idle, idle)
            .await
            .is_err());
        let cancelled = || true;
        let route = RoutedTransport::new(&cancelled);
        assert!(matches!(
            route
                .bytes(Method::POST, &url, vec![1], 1024, idle, idle)
                .await,
            Err(RoutedHttpError::Cancelled)
        ));
        assert!(route
            .bytes(Method::GET, "http://127.0.0.1/", vec![], 1024, idle, idle)
            .await
            .is_err());
    }
}
