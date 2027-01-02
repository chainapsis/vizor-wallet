//! Recovery witnesses use the same bounded, route-aware HTTPS client as receiver PIR.
use super::{RoutedHttpError, RoutedTransport, HTTP_TIMEOUT};
use http::Method;
use std::time::Duration;
use zakura_pir_client::recovery_witness::{transport::Transport, Error};

pub(crate) struct RecoveryTransport {
    route: RoutedTransport<'static, fn() -> bool>,
}

impl RecoveryTransport {
    pub(crate) fn new() -> Self {
        Self {
            route: RoutedTransport::new(&(never_cancel as fn() -> bool)),
        }
    }

    async fn request(
        &self,
        method: Method,
        url: &str,
        body: Vec<u8>,
        limit: usize,
    ) -> Result<Vec<u8>, Error> {
        let idle = Duration::from_secs(30);
        #[cfg(debug_assertions)]
        if url.starts_with("http://127.0.0.1:29874/") {
            return local_request(method, url, body, limit, idle)
                .await
                .map_err(transport_error);
        }
        self.route
            .bytes(method, url, body, limit, idle, HTTP_TIMEOUT)
            .await
            .map_err(transport_error)
    }
}

// A user-approved transaction has its own lifetime, independent of background sync.
fn never_cancel() -> bool {
    false
}

fn transport_error(error: RoutedHttpError) -> Error {
    match error {
        RoutedHttpError::HttpStatus(410) => Error::Revision,
        RoutedHttpError::HttpStatus(404 | 429) => Error::Transport("PIR unavailable".into()),
        e if e.is_server_outage() => Error::Transport("Ironwood PIR request failed".into()),
        _ => Error::Pir,
    }
}

impl Transport for RecoveryTransport {
    async fn get(&self, url: &str, limit: usize) -> Result<Vec<u8>, Error> {
        self.request(Method::GET, url, Vec::new(), limit).await
    }
    async fn post(&self, url: &str, body: Vec<u8>, limit: usize) -> Result<Vec<u8>, Error> {
        self.request(Method::POST, url, body, limit).await
    }
}

/// The local NU9 publisher is a separate process on this Mac. Never send its
/// loopback URL to an exit relay, and preserve the wallet's direct route lease.
#[cfg(debug_assertions)]
async fn local_request(
    method: Method,
    url: &str,
    body: Vec<u8>,
    limit: usize,
    idle: Duration,
) -> Result<Vec<u8>, RoutedHttpError> {
    use super::{receive_bytes, Bytes, Client, DirectRouteConnector, Full, Request, TokioExecutor};
    if crate::network_privacy::is_tor_desired() {
        return Err(RoutedHttpError::Cancelled);
    }
    let client = Client::builder(TokioExecutor::new()).build(DirectRouteConnector::new());
    let request = Request::builder()
        .method(method)
        .uri(url)
        .header(http::header::CONTENT_TYPE, "application/octet-stream")
        .body(Full::new(Bytes::from(body)))
        .map_err(|_| RoutedHttpError::Cancelled)?;
    let headers = async {
        client
            .request(request)
            .await
            .map_err(|_| RoutedHttpError::Cancelled)
    };
    receive_bytes(headers, limit, idle, HTTP_TIMEOUT, &never_cancel).await
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn expired_table_is_distinct_from_a_service_outage() {
        assert!(matches!(
            transport_error(RoutedHttpError::Cancelled),
            Error::Pir
        ));
        assert!(matches!(
            transport_error(RoutedHttpError::HttpStatus(302)),
            Error::Pir
        ));
        assert!(matches!(
            transport_error(RoutedHttpError::HttpStatus(410)),
            Error::Revision
        ));
        assert!(matches!(
            transport_error(RoutedHttpError::HttpStatus(503)),
            Error::Transport(_)
        ));
    }

    #[tokio::test]
    async fn rejects_plaintext_outside_the_local_publisher() {
        let transport = RecoveryTransport::new();
        for url in [
            "http://127.0.0.1:29874.example.invalid/head",
            "http://example.invalid/query",
        ] {
            assert!(transport.get(url, 16).await.is_err());
            assert!(transport.post(url, vec![0], 16).await.is_err());
        }
    }
}
