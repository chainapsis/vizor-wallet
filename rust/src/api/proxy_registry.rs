//! Proxy delegation registry calls for Dart (contracts-v1 §11.10 and
//! §11.11), reached only in a round created with proxy delegation.
//!
//! zcash_voting's `proxy::registry` makes every check; these calls only hand
//! its `wire` values to the bridge. Dart fetches the registry and keeps the
//! cache these calls hand back as zcash_voting's JSON, which every call that
//! takes it parses again.

use zcash_voting::proxy::registry::{self, ProvenRecord, ProvenValue, RegistryCache, RegistryView};
use zcash_voting::wire::{
    ConfirmedDelegate, DelegateLookupKind, ProxyAllocationRequest, ProxyDelegateListing,
    ProxyDelegationError, ProxyDelegationErrorKind,
};

use crate::wallet::voting::participation;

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

/// Browse: every active cached entry, ordered by handle (zcash_voting
/// `RegistryView::browse`). `registry_cache` is the stored cache as
/// [`build_proxy_registry_cache`] wrote it for `network`.
pub fn proxy_browse(
    network: String,
    registry_cache: String,
) -> Result<Vec<ProxyDelegateListing>, ProxyDelegationError> {
    let cache = parse_cache(&network, &registry_cache)?;
    Ok(RegistryView { cache: &cache }.browse())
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
    text: String,
) -> Result<Option<Vec<ProxyDelegateListing>>, ProxyDelegationError> {
    let cache = parse_cache(&network, &registry_cache)?;
    let view = RegistryView { cache: &cache };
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
///
/// Fails with `CannotVerify` when the evidence does not verify.
pub fn check_proxy_delegates(
    network: String,
    request: ProxyAllocationRequest,
    evidence: String,
    now_seconds: i64,
) -> Result<Vec<ConfirmedDelegate>, ProxyDelegationError> {
    let proven = proven_records(&network, &request, &evidence, now_seconds)?;
    Ok(registry::check_delegates(&request, &proven))
}

/// `evidence` verified as [`check_proxy_delegates`] verifies it, as the
/// proven records of `request`'s entries that zcash_voting's
/// `check_delegates` and `proxy::commit` take. Fails with `CannotVerify`
/// when the evidence does not verify.
pub(crate) fn proven_records(
    network: &str,
    request: &ProxyAllocationRequest,
    evidence: &str,
    now_seconds: i64,
) -> Result<Vec<ProvenRecord>, ProxyDelegationError> {
    let values = participation::verify_registry_entries(
        &proof_indices(request),
        network,
        evidence,
        now_seconds,
    )
    .map_err(|message| ProxyDelegationError {
        kind: ProxyDelegationErrorKind::CannotVerify,
        detail: Some(message),
    })?;
    Ok(registry::confirm_proof_requests(request)
        .into_iter()
        .zip(values)
        .map(|(request, value)| ProvenRecord {
            request,
            value: match value {
                Some(bytes) => ProvenValue::Present(bytes),
                None => ProvenValue::Absent,
            },
        })
        .collect())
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
