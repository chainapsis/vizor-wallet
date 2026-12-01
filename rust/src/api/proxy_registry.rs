//! Proxy delegation registry calls for Dart (contracts-v1 §11.10, §11.11
//! and §12), reached only behind `VIZOR_PROXY_DELEGATION_ENABLED`.
//!
//! zcash_voting's `proxy::registry` makes every check; these calls only hand
//! its `wire` values to the bridge. Dart fetches the documents and keeps
//! what these calls hand back: the registry cache as zcash_voting's JSON,
//! and the bytes of the newest wallet list that verified. Every call that
//! takes them reads them again, so a stored copy counts only while it still
//! parses or verifies.
//!
//! Vizor's wallet list signers are pinned here per network (§12.3): the
//! `valargroup` vote-manager key on mainnet and Valar's stage key on
//! testnet. A regtest build takes the key its harness signs with from
//! [`configure_regtest_wallet_list_key`], through
//! `configure_regtest_voting_participation`.

use std::sync::OnceLock;

use base64::{engine::general_purpose::STANDARD as B64, Engine};
use zcash_voting::proxy::registry::{
    self, ConfirmContext, PinnedListKey, ProvenRecord, ProvenValue, RegistryCache, RegistryError,
    RegistryView, VerifiedWalletList, WalletListPin,
};
use zcash_voting::wire::{
    ConfirmedDelegate, DelegateLookupKind, ProxyAllocationRequest, ProxyDelegateListing,
    ProxyDelegationError, ProxyDelegationErrorKind, WalletListUpdate,
};

use crate::wallet::voting::participation;

/// The wallet id Vizor's list carries and is hosted under.
pub const VIZOR_WALLET_ID: &str = "vizor";

/// The one key that signs Vizor's list on mainnet (`zvote-1`): the
/// `valargroup` vote-manager Keplr-derived key of the prod static config.
const MAIN_LIST_KEY: (&str, &str) = ("valargroup", "8oQiUWq6QDGnAgRw6U3YhnXb6JLFSXauYnWHIFmJRcw=");

/// The one key that signs Vizor's list on testnet (`svote-1`): Valar's
/// Keplr-derived key of the stage static config.
const STAGE_LIST_KEY: (&str, &str) = (
    "valar-test-keplr-derived",
    "NDygCpG+Y4T4uu8M1Sb/YG+74lUVj9XgYypUoMQMXT8=",
);

/// The key a regtest harness signs its test list with; never consulted on
/// mainnet or testnet.
static REGTEST_LIST_KEY: OnceLock<PinnedListKey> = OnceLock::new();

/// The registry cache for `network`'s vote chain, as zcash_voting's JSON,
/// from the HTTP `status` and `body` of the answer to `GET
/// /shielded-vote/v1/delegates?limit=2000` (zcash_voting
/// `RegistryCache::from_response`). It is unproven and drives display only.
pub fn build_proxy_registry_cache(
    network: String,
    status: u16,
    body: Vec<u8>,
) -> Result<String, ProxyDelegationError> {
    let cache = RegistryCache::from_response(chain_id(&network)?, status, &body)
        .map_err(|error| invalid_input(format!("registry: {error}")))?;
    serde_json::to_string(&cache).map_err(|error| invalid_input(error.to_string()))
}

/// Pins the key a regtest harness signs Vizor's test list with, given as
/// `<key_id>:<Ed25519 public key in standard base64>`. It never changes the
/// mainnet or testnet pins, and a second call must name the same key.
pub(crate) fn configure_regtest_wallet_list_key(key: &str) -> Result<(), String> {
    let (key_id, public_key) = key
        .split_once(':')
        .ok_or("a regtest wallet list key is <key_id>:<base64>")?;
    let key = pinned_key(key_id, public_key)?;
    // `set` loses to a concurrent first call; only a different key is an error.
    match REGTEST_LIST_KEY.set(key) {
        Err(key) if REGTEST_LIST_KEY.get() != Some(&key) => {
            Err("the regtest wallet list key is already set to another key".into())
        }
        _ => Ok(()),
    }
}

/// What a fetched Vizor wallet list for `network` does to `stored`, the
/// bytes Dart stored for the last adopted list (zcash_voting
/// `resolve_wallet_list`): Dart stores it on `Adopted`, when it verifies
/// against the pinned signer and is newer. A stored list that no longer
/// verifies counts as none. A document that conflicts with the stored list
/// or fails verification is logged.
pub fn resolve_proxy_wallet_list(
    network: String,
    document: Vec<u8>,
    stored: Option<Vec<u8>>,
) -> Result<WalletListUpdate, ProxyDelegationError> {
    let pin = wallet_list_pin(&network)?;
    let stored = stored.and_then(|bytes| pin.verify(&bytes).ok());
    let resolution =
        registry::resolve_wallet_list(&pin, &document, stored.as_ref()).map_err(registry_error)?;
    match resolution.update {
        WalletListUpdate::ConflictingPayload | WalletListUpdate::Rejected => log::warn!(
            "wallet list kept ({:?}{})",
            resolution.update,
            resolution
                .rejection
                .map(|name| format!(": {name}"))
                .unwrap_or_default()
        ),
        _ => {}
    }
    Ok(resolution.update)
}

/// Browse: Vizor's list rows in list order (zcash_voting
/// `RegistryView::browse`), or `None` while no verified wallet list is
/// available. `registry_cache` is the stored cache as
/// [`build_proxy_registry_cache`] wrote it for `network`, and `wallet_list`
/// the newest wallet list that verified: without one, nothing shows as
/// reviewed.
pub fn proxy_browse(
    network: String,
    registry_cache: String,
    wallet_list: Option<Vec<u8>>,
) -> Result<Option<Vec<ProxyDelegateListing>>, ProxyDelegationError> {
    let parts = ViewParts::new(&network, &registry_cache, wallet_list.as_deref())?;
    let browse = parts.view().browse();
    Ok((!browse.list_unavailable).then_some(browse.listed))
}

/// The add dialog's find, over what [`proxy_browse`] reads: paste or scan
/// of the first canonical `sv1…` address in `text`, the address alone or a
/// whole copied post, gives its delegate, or `None` when no cached entry
/// has it (zcash_voting `RegistryView::lookup`). Text without such an
/// address is an exact handle search over the live entries, with or
/// without its `@` (`RegistryView::search`).
pub fn find_proxy_delegates(
    network: String,
    registry_cache: String,
    wallet_list: Option<Vec<u8>>,
    text: String,
) -> Result<Option<Vec<ProxyDelegateListing>>, ProxyDelegationError> {
    let parts = ViewParts::new(&network, &registry_cache, wallet_list.as_deref())?;
    let view = parts.view();
    let lookup = view.lookup(&text);
    Ok(match lookup.kind {
        DelegateLookupKind::Found => lookup.listing.map(|listing| vec![listing]),
        DelegateLookupKind::NotFound => None,
        DelegateLookupKind::Unrecognized => Some(view.search(&text)),
    })
}

/// The pre-proving check of `request` at confirm (zcash_voting
/// `check_delegates`, contracts-v1 §11.11): `evidence` is verified under
/// `network`'s bundled trust anchor at `now_seconds`, then each choice gets
/// its verdict and listing, in request order. The evidence is a signed
/// header, its validators and one proven `abci_query` answer per key of
/// [`proxy_registry_proof_keys`], which Rust derives again to verify them.
/// `wallet_list` is the stored list, which only labels the listings.
///
/// Fails with `CannotVerify` when the evidence does not verify.
pub fn check_proxy_delegates(
    network: String,
    wallet_list: Option<Vec<u8>>,
    request: ProxyAllocationRequest,
    evidence: String,
    now_seconds: i64,
) -> Result<Vec<ConfirmedDelegate>, ProxyDelegationError> {
    let indices = proof_indices(&request);
    let values = participation::verify_registry_entries(&indices, &network, &evidence, now_seconds)
        .map_err(|message| ProxyDelegationError {
            kind: ProxyDelegationErrorKind::CannotVerify,
            detail: Some(message),
        })?;
    let proven: Vec<ProvenRecord> = registry::confirm_proof_requests(&request)
        .into_iter()
        .zip(values)
        .map(|(request, value)| ProvenRecord {
            request,
            value: match value {
                Some(bytes) => ProvenValue::Present(bytes),
                None => ProvenValue::Absent,
            },
        })
        .collect();
    let wallet_list = verified_list(&network, wallet_list.as_deref());
    let context = ConfirmContext {
        wallet_list: wallet_list.as_ref(),
    };
    Ok(registry::check_delegates(&context, &request, &proven))
}

/// The `vote` store keys, lowercase hex, that [`check_proxy_delegates`]
/// takes the evidence of for `request`: each distinct chosen entry once, in
/// request order (zcash_voting `confirm_proof_requests`).
pub fn proxy_registry_proof_keys(request: ProxyAllocationRequest) -> Vec<String> {
    registry::confirm_proof_requests(&request)
        .iter()
        .map(|proof| hex::encode(proof.store_key()))
        .collect()
}

/// The delegate indices `request` proves, as
/// [`registry::confirm_proof_requests`] lists them.
fn proof_indices(request: &ProxyAllocationRequest) -> Vec<u32> {
    registry::confirm_proof_requests(request)
        .iter()
        .map(|proof| proof.delegate_index)
        .collect()
}

/// Vizor's list pin for `network`'s vote chain.
fn wallet_list_pin(network: &str) -> Result<WalletListPin, ProxyDelegationError> {
    let key = match network {
        "main" => pinned_key(MAIN_LIST_KEY.0, MAIN_LIST_KEY.1).map_err(invalid_input)?,
        "test" => pinned_key(STAGE_LIST_KEY.0, STAGE_LIST_KEY.1).map_err(invalid_input)?,
        "regtest" => REGTEST_LIST_KEY
            .get()
            .cloned()
            .ok_or_else(|| invalid_input("no regtest wallet list key is configured"))?,
        _ => return Err(invalid_input(format!("unknown network {network}"))),
    };
    Ok(WalletListPin {
        wallet_id: VIZOR_WALLET_ID.to_owned(),
        chain_id: chain_id(network)?,
        keys: vec![key],
    })
}

/// The stored list `bytes` verified again under `network`'s pin, or `None`
/// when there is none, the network pins no key, or it no longer verifies.
fn verified_list(network: &str, bytes: Option<&[u8]>) -> Option<VerifiedWalletList> {
    let pin = wallet_list_pin(network).ok()?;
    pin.verify(bytes?)
        .map_err(|error| log::warn!("stored wallet list: {}", error.name()))
        .ok()
}

/// A pinned key from its id and standard base64 public key.
fn pinned_key(key_id: &str, public_key: &str) -> Result<PinnedListKey, String> {
    let bytes = B64
        .decode(public_key)
        .map_err(|_| format!("{key_id}'s public key is not base64"))?;
    let public_key = <[u8; 32]>::try_from(bytes)
        .map_err(|_| format!("{key_id}'s public key is not 32 bytes"))?;
    if key_id.is_empty() || key_id.len() > 64 {
        return Err("a key id is 1 to 64 bytes".into());
    }
    Ok(PinnedListKey {
        key_id: key_id.to_owned(),
        public_key,
    })
}

/// The view's stored documents, read again.
struct ViewParts {
    cache: RegistryCache,
    wallet_list: Option<VerifiedWalletList>,
}

impl ViewParts {
    /// Reads the stored `cache`, which must parse for `network`'s chain,
    /// and `wallet_list`, which counts as absent when it no longer verifies.
    fn new(
        network: &str,
        cache: &str,
        wallet_list: Option<&[u8]>,
    ) -> Result<Self, ProxyDelegationError> {
        Ok(Self {
            cache: parse_cache(network, cache)?,
            wallet_list: verified_list(network, wallet_list),
        })
    }

    /// zcash_voting's view over these parts.
    fn view(&self) -> RegistryView<'_> {
        RegistryView {
            cache: &self.cache,
            wallet_list: self.wallet_list.as_ref(),
        }
    }
}

/// The stored registry cache, which must describe `network`'s vote chain.
fn parse_cache(network: &str, json: &str) -> Result<RegistryCache, ProxyDelegationError> {
    let cache: RegistryCache = serde_json::from_str(json)
        .map_err(|error| invalid_input(format!("stored registry cache: {error}")))?;
    let chain_id = chain_id(network)?;
    if cache.chain_id() != chain_id {
        return Err(invalid_input(format!(
            "the stored registry cache is chain {}'s, not {chain_id}'s",
            cache.chain_id()
        )));
    }
    Ok(cache)
}

/// The vote chain id the participation reader trusts for `network`.
fn chain_id(network: &str) -> Result<String, ProxyDelegationError> {
    participation::vote_chain_id(network).map_err(invalid_input)
}

/// The bridge form of a registry error.
fn registry_error(error: RegistryError) -> ProxyDelegationError {
    invalid_input(error.to_string())
}

/// A registry call refused its input, as zcash_voting's description,
/// which names no account data: Dart passed a malformed value, or a
/// document failed its checks.
fn invalid_input(message: impl Into<String>) -> ProxyDelegationError {
    ProxyDelegationError {
        kind: ProxyDelegationErrorKind::Other,
        detail: Some(message.into()),
    }
}

#[cfg(test)]
mod tests;
