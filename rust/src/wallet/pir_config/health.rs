//! Public metadata preflight. This checks the installed client's formats, not
//! wallet-specific coverage. Only a real session can accept a chain anchor.
use crate::wallet::network::private_lookup_chain;
use std::sync::Mutex;
use zakura_pir_client::{enhance, receiver, status, transparent};
use zakura_pir_protocol::transparent::shard::SCHEMA;
use zcash_protocol::consensus::NetworkType;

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
) -> Result<(u32, u32, u32, u32), Rejection> {
    use Rejection::*;
    let (network, genesis) = private_lookup_chain();
    let network = match network {
        NetworkType::Test => "test",
        _ => "main",
    };
    let genesis_display = hex::encode(genesis.iter().rev().copied().collect::<Vec<_>>());
    // v12 can answer some pre-NU8 legacy reads but cannot serve the entire
    // wallet. A product's /v1 route says nothing about its published schema.
    #[derive(serde::Deserialize)]
    struct Header {
        schema: String,
        network: String,
        genesis_hash: Option<String>,
        covered_through: Option<u32>,
    }
    let header: Header = serde_json::from_slice(transparent).map_err(|_| Invalid)?;
    if header.schema != SCHEMA
        || header.network != network
        || header.genesis_hash != Some(genesis_display)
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
        || manifest.network != network
    {
        return Err(Incompatible);
    }
    manifest.validate().map_err(|_| Invalid)?;
    let head: receiver::inventory::Head = serde_json::from_slice(receiver).map_err(|_| Invalid)?;
    head.validate(&genesis).map_err(|err| match err {
        receiver::session::Error::Unsupported => Incompatible,
        _ => Invalid,
    })?;
    let snapshot: status::Manifest = serde_json::from_slice(status).map_err(|_| Invalid)?;
    if snapshot.network != genesis {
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
        header.covered_through.unwrap_or(0),
    ))
}

// Explicit Custom changes clear the selected base before waiting for the
// previous requests to drain. Late clients must not start another request
// on their captured origin, even if the preference write is interrupted.
static REQUESTS: tokio::sync::RwLock<()> = tokio::sync::RwLock::const_new(());

pub(crate) struct Request {
    epoch: Epoch,
    _lease: tokio::sync::RwLockReadGuard<'static, ()>,
}

impl Request {
    pub(crate) fn current(&self) -> bool {
        self.epoch == Epoch::current()
    }
}

pub(crate) async fn admit(url: &str) -> Option<Request> {
    let epoch = Epoch::current();
    let lease = REQUESTS.read().await;
    if super::process_selection().generation() != 0 && Scope::capture(url).is_none() {
        return None;
    }
    (epoch == Epoch::current()).then_some(Request {
        epoch,
        _lease: lease,
    })
}

pub(crate) async fn drain() {
    drop(REQUESTS.write().await);
}

// A bounded mailbox per selected origin and network route. No wallet
// identifiers, URLs, heights or transaction data cross this boundary.
#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub(crate) struct Epoch(u64, u64);

impl Epoch {
    pub(crate) fn current() -> Self {
        Self(
            super::process_selection().generation(),
            crate::network_privacy::route_revision(),
        )
    }

    fn for_base(base: &str) -> Option<Self> {
        let epoch = Self::current();
        (super::selected_server_base().as_deref() == Some(base) && epoch == Self::current())
            .then_some(epoch)
    }
}

#[derive(Clone, Copy)]
pub(crate) struct Scope(Epoch, u8);

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) enum Outcome {
    Outage,
    Incompatible,
    Refused,
    Success,
    Behind,
}

fn product_at(base: &str, url: &str) -> Option<super::PirProduct> {
    let suffix = url.strip_prefix(base)?;
    super::PirProduct::ALL.into_iter().find(|product| {
        suffix
            .strip_prefix(product.route_prefix())
            .is_some_and(|path| path.starts_with('/'))
    })
}

impl Scope {
    pub(crate) fn product(base: &str, product: super::PirProduct) -> Option<Self> {
        use super::PirProduct::*;
        let mask = match product {
            Enhance => 1,
            Status => 2,
            Receiver => 4,
            Transparent => 8,
            RecoveryWitness => 16,
            Discovery => 32,
        };
        Some(Self(Epoch::for_base(base)?, mask))
    }

    pub(crate) fn capture(url: &str) -> Option<Self> {
        let base = super::selected_server_base()?;
        let product = product_at(&base, url)?;
        Self::product(&base, product)
    }

    // True only when a listed alternative is permitted for this generation.
    pub(crate) fn report(self, outcome: Outcome) -> bool {
        let mut mailbox = MAILBOX.lock().unwrap_or_else(|e| e.into_inner());
        if self.0 != Epoch::current() {
            return false;
        }
        mailbox.record(self, outcome);
        mailbox.fallback
    }
}

#[derive(Clone, Copy, Default, PartialEq, Eq, Debug)]
pub(crate) struct Health {
    pub receipt: u32,
    pub outage: bool,
    pub incompatible: bool,
    pub refused: u8,
    pub succeeded: u8,
    pub behind: u8,
}

#[derive(Default)]
struct Mailbox {
    epoch: Option<Epoch>,
    sequence: u32,
    fallback: bool,
    // Freeze the read batch. Requests that finish while Dart is choosing
    // accumulate separately, so acknowledging one batch never clears another.
    reading: Health,
    pending: Health,
}

impl Mailbox {
    fn select(&mut self, epoch: Epoch) {
        if self.epoch != Some(epoch) {
            *self = Self {
                epoch: Some(epoch),
                // A route change invalidates observations, but the user's
                // permission to use listed alternatives belongs to the base.
                fallback: self.fallback && self.epoch.is_some_and(|old| old.0 == epoch.0),
                sequence: self.sequence,
                ..Self::default()
            };
        }
    }

    fn record(&mut self, Scope(epoch, mask): Scope, outcome: Outcome) {
        self.select(epoch);
        if self.pending.receipt == 0 {
            self.sequence = self.sequence.wrapping_add(1).max(1);
            self.pending.receipt = self.sequence;
        }
        let pending = &mut self.pending;
        // Collapse the many HTTP exchanges of one pass into one indication
        // per product. Only completed query work reports success.
        match outcome {
            Outcome::Outage => pending.outage = true,
            Outcome::Incompatible => pending.incompatible = true,
            Outcome::Behind => pending.behind |= mask,
            Outcome::Refused => pending.refused |= mask,
            Outcome::Success => {
                // A later refusal starts a new series. Retain the reset
                // bit even if that refusal arrives before the next poll.
                pending.succeeded |= mask;
                pending.refused &= !mask;
                pending.behind &= !mask;
            }
        }
    }
    fn peek(&mut self, epoch: Epoch) -> Health {
        self.select(epoch);
        if self.reading.receipt == 0 {
            self.reading = std::mem::take(&mut self.pending);
        }
        self.reading
    }
    fn ack(&mut self, epoch: Epoch, receipt: u32) {
        if self.epoch == Some(epoch) && self.reading.receipt == receipt {
            self.reading = Health::default();
        }
    }
}

static MAILBOX: std::sync::LazyLock<Mutex<Mailbox>> = std::sync::LazyLock::new(Default::default);

pub(crate) fn peek(base: &str) -> Health {
    let mut mailbox = MAILBOX.lock().unwrap_or_else(|e| e.into_inner());
    Epoch::for_base(base)
        .map(|epoch| mailbox.peek(epoch))
        .unwrap_or_default()
}

pub(crate) fn acknowledge(base: &str, receipt: u32) {
    let mut mailbox = MAILBOX.lock().unwrap_or_else(|e| e.into_inner());
    if let Some(epoch) = Epoch::for_base(base) {
        mailbox.ack(epoch, receipt);
    }
}

pub(crate) fn allow_fallback(base: &str, allowed: bool) {
    let mut mailbox = MAILBOX.lock().unwrap_or_else(|e| e.into_inner());
    if let Some(epoch) = Epoch::for_base(base) {
        mailbox.select(epoch);
        mailbox.fallback = allowed;
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn recovery_requests_must_stay_under_the_selected_base() {
        use super::super::PirProduct;
        let base = "https://server.example/pir";
        for operation in ["head", "public/table", "query"] {
            let url = format!("{base}/recovery-witness/v1/{operation}");
            assert_eq!(product_at(base, &url), Some(PirProduct::RecoveryWitness));
            assert_eq!(product_at("https://previous.example/pir", &url), None);
        }
        for suffix in ["2/recovery-witness/v1/head", "/recovery-witness/v10/query"] {
            assert_eq!(product_at(base, &format!("{base}{suffix}")), None);
        }
    }

    #[test]
    fn replacement_policy_follows_the_base_across_route_changes() {
        let mut m = Mailbox::default();
        m.select(Epoch(1, 1));
        m.fallback = true;
        m.select(Epoch(1, 2));
        assert!(m.fallback);
        m.select(Epoch(2, 2));
        assert!(!m.fallback);
    }

    #[test]
    fn success_resets_only_earlier_strikes_for_its_product() {
        let mut m = Mailbox::default();
        let epoch = Epoch(1, 2);
        for product in [1, 2] {
            m.record(Scope(epoch, product), Outcome::Refused);
            m.record(Scope(epoch, product), Outcome::Behind);
        }
        m.record(Scope(epoch, 1), Outcome::Success);
        assert_eq!(m.pending.refused, 2);
        assert_eq!(m.pending.behind, 2);
        m.record(Scope(epoch, 1), Outcome::Refused);
        let h = m.peek(epoch);
        assert_eq!((h.succeeded, h.refused, h.behind), (1, 3, 2));
    }

    #[test]
    fn receipt_survives_retries_and_keeps_concurrent_events() {
        let mut m = Mailbox::default();
        let epoch = Epoch(1, 2);
        m.record(Scope(epoch, 1), Outcome::Refused);
        m.record(Scope(epoch, 1), Outcome::Refused);
        m.record(Scope(epoch, 2), Outcome::Success);
        let first = m.peek(epoch);
        assert_eq!((first.refused, first.succeeded), (1, 2));
        m.record(Scope(epoch, 4), Outcome::Incompatible);
        assert_eq!(m.peek(epoch), first);
        m.ack(epoch, first.receipt);
        let next = m.peek(epoch);
        assert!(next.incompatible);
        m.ack(epoch, first.receipt);
        assert_eq!(m.peek(epoch), next);
        m.ack(epoch, next.receipt);
        assert_eq!(m.peek(epoch), Health::default());
        for changed in [Epoch(1, 3), Epoch(2, 2)] {
            m.record(Scope(epoch, 1), Outcome::Outage);
            m.peek(epoch);
            m.record(Scope(epoch, 4), Outcome::Behind);
            assert_eq!(m.peek(changed), Health::default());
        }
    }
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
}
