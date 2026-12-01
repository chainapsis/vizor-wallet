//! Boundary checks for the registry bridge, on registry answers built the
//! way the chain builds them: one happy path per call, the verdict mapping,
//! and what Vizor owns (the cache's chain). zcash_voting's own tests cover
//! the rules behind each call. The tests run on `regtest`.

use serde_json::{json, Value};
use zcash_vote_delegate::{DelegateAddress, DelegateStatus, ProxyDelegateEntry};
use zcash_voting::wire::ProxyDelegateChoice;

use super::*;

/// The wallet network the tests use; its vote chain is [`CHAIN_ID`].
const NETWORK: &str = "regtest";
/// The vote chain the tests' regtest anchor names.
const CHAIN_ID: &str = "svote-1";
/// The round under test.
const ROUND_ID: &str = "0101010101010101010101010101010101010101010101010101010101010101";
/// When the tests' evidence is checked.
const NOW: i64 = 1_790_000_000;

/// Sets the shared regtest anchor.
fn pin_regtest() {
    participation::configure_test_regtest_trust();
}

/// Delegate address number `seed`.
fn address(seed: u8) -> DelegateAddress {
    DelegateAddress::from_bytes([seed; 20])
}

/// The active entry `index` of `handle`, with address number `index`.
fn entry(index: u32, handle: &str) -> ProxyDelegateEntry {
    ProxyDelegateEntry {
        index,
        address: address(index as u8),
        handle: handle.to_owned(),
        proof_id: format!("17900000000000000{index:02}"),
        status: DelegateStatus::Active,
        status_reason: 0,
        registered_height: 10,
    }
}

/// The registry under test: `alice`, `bob` suspended, `carol` retired, and
/// `dave` at a later index.
fn registry() -> Vec<ProxyDelegateEntry> {
    vec![
        entry(1, "alice"),
        ProxyDelegateEntry {
            status: DelegateStatus::Suspended,
            status_reason: 4,
            ..entry(2, "bob")
        },
        ProxyDelegateEntry {
            status: DelegateStatus::Retired,
            ..entry(3, "carol")
        },
        entry(21, "dave"),
    ]
}

/// `entry` as the REST API writes it, zero values omitted.
fn entry_json(entry: &ProxyDelegateEntry) -> Value {
    let mut value = json!({
        "index": entry.index,
        "address": entry.address.encode(),
        "handle": entry.handle,
        "proof_id": entry.proof_id,
        "registered_height": entry.registered_height,
    });
    if entry.status != DelegateStatus::Active {
        value["status"] = json!(entry.status.code());
    }
    if entry.status_reason != 0 {
        value["status_reason"] = json!(entry.status_reason);
    }
    value
}

/// The registry answer holding `entries`.
fn registry_body(entries: &[ProxyDelegateEntry]) -> Vec<u8> {
    let delegates: Vec<Value> = entries.iter().map(entry_json).collect();
    json!({ "delegates": delegates }).to_string().into_bytes()
}

/// The registry cache of [`registry`].
fn cache_json() -> String {
    build_proxy_registry_cache(NETWORK.to_owned(), 200, registry_body(&registry())).unwrap()
}

/// The delegates Vizor features: the first three entries of [`registry`].
fn featured() -> Vec<FeaturedDelegate> {
    registry()[..3]
        .iter()
        .map(|entry| FeaturedDelegate {
            index: entry.index,
            handle: entry.handle.clone(),
            address: entry.address.encode(),
            display_name: format!("Delegate {}", entry.index),
        })
        .collect()
}

/// [`proxy_browse`] over [`registry`] and [`featured`].
fn browse() -> Vec<ProxyDelegateListing> {
    pin_regtest();
    proxy_browse(NETWORK.to_owned(), cache_json(), featured()).unwrap()
}

/// [`find_proxy_delegates`] for `text` over what [`browse`] reads.
fn find(text: &str) -> Option<Vec<ProxyDelegateListing>> {
    pin_regtest();
    find_proxy_delegates(
        NETWORK.to_owned(),
        cache_json(),
        featured(),
        text.to_owned(),
    )
    .unwrap()
}

/// The choice of `listing` as the delegator picked it.
fn choice(listing: &ProxyDelegateListing) -> ProxyDelegateChoice {
    ProxyDelegateChoice {
        delegate_index: listing.index,
        percent_bps: 1_000,
        handle: listing.handle.clone(),
        address: listing.address.clone(),
    }
}

#[test]
fn the_registry_answer_builds_a_cache_for_its_chain() {
    pin_regtest();
    assert!(build_proxy_registry_cache(NETWORK.to_owned(), 503, Vec::new()).is_err());
    // A cache stored for another chain never backs a view.
    let other = cache_json().replace(CHAIN_ID, "zvote-1");
    assert!(proxy_browse(NETWORK.to_owned(), other, featured()).is_err());
}

#[test]
fn browse_reads_the_stored_cache_and_the_featured_rows() {
    let listed = browse();
    assert_eq!(
        listed
            .iter()
            .map(|listing| listing.index)
            .collect::<Vec<_>>(),
        [1, 2, 3]
    );
    assert!(listed[0].reviewed);
    assert_eq!(listed[0].display_name.as_deref(), Some("Delegate 1"));
}

#[test]
fn find_tries_an_address_then_a_handle() {
    let alice = browse().remove(0);
    let post = format!("Delegate to me: {} #shieldedvote", address(1).encode());
    assert_eq!(find(&post), Some(vec![alice.clone()]));
    assert_eq!(find(&address(99).encode()), None, "an unknown address");
    assert_eq!(find(" @Alice "), Some(vec![alice]));
    assert_eq!(find("hello"), Some(Vec::new()));
}

#[test]
fn the_pre_proving_check_proves_each_chosen_entry_once() {
    let alice = choice(&browse()[0]);
    let request = ProxyAllocationRequest {
        round_id: ROUND_ID.to_owned(),
        choices: vec![alice.clone(), alice, choice(&find("dave").unwrap()[0])],
    };
    assert_eq!(
        proxy_registry_proof_keys(request.clone()),
        ["1a0100000001", "1a0100000015"]
    );
    // Evidence the bundled anchor never signed proves nothing.
    let refused = check_proxy_delegates(
        NETWORK.to_owned(),
        featured(),
        request,
        "{}".to_owned(),
        NOW,
    )
    .unwrap_err();
    assert_eq!(refused.kind, ProxyDelegationErrorKind::CannotVerify);
}
