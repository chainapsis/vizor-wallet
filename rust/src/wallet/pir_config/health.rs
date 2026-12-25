//! Public metadata preflight. This checks the installed client's formats, not
//! wallet-specific coverage. Only a real session can accept a chain anchor.
use std::sync::Mutex;
use zakura_pir_client::{enhance, receiver, status, transparent};
use zakura_pir_protocol::transparent::{filter::MAINNET_GENESIS_DISPLAY, shard::SCHEMA};

#[derive(Debug, PartialEq)]
pub(crate) enum Rejection {
    Incompatible,
    Stale,
    Invalid,
}

pub(crate) fn inspect(
    transparent: &[u8],
    enhance: &[u8],
    status: &[u8],
    receiver: &[u8],
    now_ms: u64,
) -> Result<(u32, u32, u32), Rejection> {
    use Rejection::*;
    // v12 can answer some pre-NU8 legacy reads but cannot serve the entire
    // wallet. A product's /v1 route says nothing about its published schema.
    #[derive(serde::Deserialize)]
    struct Header {
        schema: String,
        network: String,
        genesis_hash: Option<String>,
    }
    let header: Header = serde_json::from_slice(transparent).map_err(|_| Invalid)?;
    if header.schema != SCHEMA
        || header.network != "main"
        || header.genesis_hash.as_deref() != Some(MAINNET_GENESIS_DISPLAY)
    {
        return Err(Incompatible);
    }
    let geometry = transparent::engine::parse_init(transparent).map_err(|_| Invalid)?;
    if geometry.geometries.is_empty() {
        return Err(Invalid);
    }
    let manifest: enhance::Manifest = serde_json::from_slice(enhance).map_err(|_| Invalid)?;
    if manifest.schema_version != enhance::SCHEMA_VERSION
        || manifest.protocol_revision != enhance::PROTOCOL_REVISION
        || manifest.network != "main"
    {
        return Err(Incompatible);
    }
    manifest.validate().map_err(|_| Invalid)?;
    let head: receiver::inventory::Head = serde_json::from_slice(receiver).map_err(|_| Invalid)?;
    head.validate(&receiver::MAINNET_GENESIS)
        .map_err(|err| match err {
            receiver::session::Error::Unsupported => Incompatible,
            _ => Invalid,
        })?;
    let snapshot: status::Manifest = serde_json::from_slice(status).map_err(|_| Invalid)?;
    if snapshot.network != receiver::MAINNET_GENESIS {
        return Err(Incompatible);
    }
    snapshot.fresh(now_ms).map_err(|err| match err {
        status::Error::Unsupported => Incompatible,
        status::Error::Stale => Stale,
        _ => Invalid,
    })?;
    Ok((
        manifest.anchor_height.try_into().map_err(|_| Invalid)?,
        snapshot.anchor_height,
        head.end_height,
    ))
}

// No identifiers, query data or request URLs cross the reporting boundary.
// Ignore late failures after a route change or switch (including A -> B -> A).
#[derive(Clone, Copy, PartialEq, Eq)]
pub(crate) struct Scope(u64, u64);

impl Scope {
    fn current() -> Self {
        Self(
            super::process_selection().generation(),
            crate::network_privacy::route_revision(),
        )
    }

    pub(crate) fn capture(url: &str) -> Option<Self> {
        let scope = Self::current();
        let base = super::selected_server_base()?;
        let suffix = url.strip_prefix(&base)?;
        (suffix.is_empty()
            || [
                "/enhance/v1/",
                "/status/v1/",
                "/transparent/v1/",
                "/receiver/v1/",
            ]
            .iter()
            .any(|path| suffix.starts_with(path)))
        .then_some(scope)
    }

    pub(crate) fn report(self, incompatible: bool) {
        let mut pending = FAILURES.lock().unwrap_or_else(|e| e.into_inner());
        if self == Self::current() {
            pending.record(self, incompatible);
        }
    }
}

#[derive(Default)]
struct Failures {
    scope: Option<Scope>,
    count: u8,
    incompatible: bool,
}

impl Failures {
    fn record(&mut self, scope: Scope, incompatible: bool) {
        if self.scope != Some(scope) {
            *self = Self {
                scope: Some(scope),
                ..Self::default()
            };
        }
        self.count = self.count.saturating_add(1);
        self.incompatible |= incompatible;
    }

    fn take(&mut self, scope: Scope) -> (u8, bool) {
        let old = std::mem::take(self);
        if old.scope == Some(scope) {
            (old.count, old.incompatible)
        } else {
            (0, false)
        }
    }
}

static FAILURES: Mutex<Failures> = Mutex::new(Failures {
    scope: None,
    count: 0,
    incompatible: false,
});

pub(crate) fn take_failures(base: &str) -> (u8, bool) {
    let mut pending = FAILURES.lock().unwrap_or_else(|e| e.into_inner());
    if super::selected_server_base().as_deref() != Some(base) {
        return (0, false);
    }
    pending.take(Scope::current())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn legacy_publication_is_incompatible_even_if_ping_succeeded() {
        let legacy = br#"{"network":"main","schema":"transparent-shard-v12"}"#;
        assert_eq!(
            inspect(legacy, &[], &[], &[], 0),
            Err(Rejection::Incompatible)
        );
        assert_eq!(inspect(b"{}", &[], &[], &[], 0), Err(Rejection::Invalid));
    }

    #[test]
    fn mainnet_name_cannot_override_incorrect_genesis() {
        let header = serde_json::json!({
            "network": "main", "schema": SCHEMA, "genesis_hash": "00".repeat(32)
        });
        assert_eq!(
            inspect(&serde_json::to_vec(&header).unwrap(), &[], &[], &[], 0),
            Err(Rejection::Incompatible)
        );
    }

    #[test]
    fn errors_are_consumed_once_on_the_original_route_and_server_only() {
        let mut f = Failures::default();
        let scope = Scope(1, 2);
        f.record(scope, true);
        f.record(scope, false);
        assert_eq!(f.take(scope), (2, true));
        assert_eq!(f.take(scope), (0, false));
        for changed in [Scope(2, 2), Scope(1, 3)] {
            f.record(scope, true);
            assert_eq!(f.take(changed), (0, false));
        }
    }
}
