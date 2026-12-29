//! One transparent history publication per recovery run. Only response bytes
//! cross account boundaries. Every account still runs Zakura's preflight,
//! including its map digest, schema, limits and chain checks.
use std::future::Future;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Arc;

use super::{HttpFailure, HttpMethod, HttpReply, HttpRequest};
use crate::wallet::pir_config::health::Epoch;
use tokio::sync::OnceCell;

type Response = Result<HttpReply, HttpFailure>;

/// The coordinator owns this for one wallet, run and source. Retire both
/// documents together on any indication that the publication has changed.
/// The rest of that run then uses ordinary independent requests.
pub(in crate::wallet::sync_engine) struct Publication {
    epoch: Epoch,
    retired: AtomicBool,
    map: OnceCell<HttpReply>,
    init: OnceCell<HttpReply>,
}

impl Publication {
    pub(in crate::wallet::sync_engine) fn new() -> Arc<Self> {
        Arc::new(Self {
            epoch: Epoch::current(),
            retired: AtomicBool::new(false),
            map: OnceCell::new(),
            init: OnceCell::new(),
        })
    }

    pub(in crate::wallet::sync_engine) fn retire(&self) {
        self.retired.store(true, Ordering::Release);
    }
}

/// Per exchange. A second Map or Init is a request for fresh data, including
/// Zakura's retry when Init names a different map.
pub(super) struct Preflight {
    shared: Arc<Publication>,
    read_map: AtomicBool,
    read_init: AtomicBool,
}

impl Preflight {
    pub(super) fn new(shared: Arc<Publication>) -> Self {
        Self {
            shared,
            read_map: AtomicBool::new(false),
            read_init: AtomicBool::new(false),
        }
    }

    pub(super) async fn send(
        &self,
        request: &HttpRequest,
        fetch: impl Future<Output = Response>,
    ) -> Response {
        let shared = &self.shared;
        if shared.retired.load(Ordering::Acquire) || shared.epoch != Epoch::current() {
            return fetch.await;
        }
        let slot = match (
            request.method,
            request.path.as_str(),
            request.body.is_empty(),
        ) {
            (HttpMethod::Get, "/transparent/v1/filters/shards", true) => {
                Some((&self.read_map, &shared.map))
            }
            (HttpMethod::Get, "/transparent/v1/shards/init", true) => {
                Some((&self.read_init, &shared.init))
            }
            _ => None,
        };
        let Some((seen, cell)) = slot else {
            let result = fetch.await;
            if matches!(&result, Ok(reply) if matches!(reply.status, 409 | 410)) {
                shared.retire();
            }
            return result;
        };
        if seen.swap(true, Ordering::Relaxed) {
            shared.retire();
            return fetch.await;
        }

        // The lock is async and cancellation-safe, even across the accounts'
        // distinct runtimes. Dropping the initializer releases waiting peers.
        let result = cell
            .get_or_try_init(|| async {
                match fetch.await {
                    Ok(reply) if reply.status == 200 => Ok(reply),
                    other => Err(other),
                }
            })
            .await;
        match result {
            Ok(reply) if reply.body.len() > request.limit => Err(HttpFailure::TooLarge),
            Ok(reply) => Ok(reply.clone()),
            Err(other) => other,
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::network_privacy::test_route_policy::lock_route_policy;
    use futures::poll;
    use std::future::pending;

    fn map() -> HttpRequest {
        let path = "/transparent/v1/filters/shards".to_owned();
        HttpRequest {
            method: HttpMethod::Get,
            template: path.clone(),
            path,
            body: vec![],
            limit: 10,
            error_limit: 0,
        }
    }

    async fn reply(status: u16) -> Response {
        Ok(HttpReply {
            status,
            body: vec![1, 2],
            ..Default::default()
        })
    }

    #[tokio::test]
    async fn dropping_the_owner_releases_the_waiter_and_failures_are_not_cached() {
        let _policy = lock_route_policy();
        let shared = Publication::new();
        let map = map();
        let first = Preflight::new(shared.clone());
        let second = Preflight::new(shared.clone());
        let mut owner = Box::pin(first.send(&map, pending()));
        assert!(poll!(&mut owner).is_pending());
        let mut waiter = Box::pin(second.send(&map, reply(503)));
        assert!(poll!(&mut waiter).is_pending());
        drop(owner);
        assert_eq!(waiter.await.unwrap().status, 503);
        assert_eq!(
            Preflight::new(shared.clone())
                .send(&map, reply(200))
                .await
                .unwrap()
                .status,
            200
        );
        let mut smaller = map.clone();
        smaller.limit = 1;
        assert_eq!(
            Preflight::new(shared).send(&smaller, reply(500)).await,
            Err(HttpFailure::TooLarge)
        );
    }

    #[tokio::test]
    async fn route_and_server_changes_invalidate_even_when_returning_to_the_original_route() {
        use crate::wallet::pir_config::process_selection;
        if crate::wallet::db::isolated_test(
            module_path!(),
            "route_and_server_changes_invalidate_even_when_returning_to_the_original_route",
        ) {
            return;
        }
        let _policy = lock_route_policy();
        for change_server in [false, true] {
            let shared = Publication::new();
            let get = || Preflight::new(shared.clone());
            get().send(&map(), reply(200)).await.unwrap();
            assert_eq!(get().send(&map(), reply(503)).await.unwrap().status, 200);
            if change_server {
                let selection = process_selection();
                selection.finish_switch(
                    selection
                        .begin_switch(Some("https://other.example"))
                        .unwrap()
                        .unwrap(),
                );
            } else {
                crate::network_privacy::begin_tor_enable();
                crate::network_privacy::disable_tor();
            }
            assert_eq!(get().send(&map(), reply(503)).await.unwrap().status, 503);
        }
    }
}
