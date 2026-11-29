//! Boundary checks for the registry bridge, on documents built the way the
//! chain and the config repo build them: one happy path per call, the
//! verdict mapping, and what Vizor owns (list key pinning, the cache's
//! chain).
//! zcash_voting's own tests cover the rules behind each call. The tests run
//! on `regtest`, whose list key a harness pins.

use base64::engine::general_purpose::STANDARD as BASE64;
use ed25519_consensus::SigningKey;
use serde_json::{json, Value};
use zcash_vote_delegate::{
    DelegateAddress, DelegateStatus, ProxyDelegateEntry, WalletList, WalletListRow,
};
use zcash_voting::wire::{
    DelegateEntryStatus, DelegateLookupKind, ProxyDelegateChoice, WalletListUpdate,
};

use super::*;

/// The wallet network the tests use; its vote chain is [`CHAIN_ID`].
const NETWORK: &str = "regtest";
/// The vote chain the tests' regtest anchor names.
const CHAIN_ID: &str = "svote-1";
/// The round under test.
const ROUND_ID: &str = "0101010101010101010101010101010101010101010101010101010101010101";
/// When the tests' wallet list was signed.
const ISSUED_AT: u64 = 1_790_000_000;
/// The `key_id` the regtest harness signs with.
const LIST_KEY_ID: &str = "vizor-regtest";

/// The key the regtest list is signed with.
fn list_signer() -> SigningKey {
    SigningKey::from([9; 32])
}

/// Pins [`list_signer`] for regtest on the shared regtest anchor.
fn pin_regtest() {
    participation::configure_test_regtest_trust();
    configure_regtest_wallet_list_key(
        LIST_KEY_ID.to_owned(),
        BASE64.encode(list_signer().verification_key().to_bytes()),
    )
    .unwrap();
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

/// Vizor's row that describes `entry`.
fn row(entry: &ProxyDelegateEntry) -> WalletListRow {
    WalletListRow {
        index: entry.index,
        handle: entry.handle.clone(),
        address: entry.address.encode(),
        name: format!("Delegate {}", entry.index),
    }
}

/// Version `version` of Vizor's list: the first three entries of
/// [`registry`].
fn wallet_list(version: u64) -> WalletList {
    WalletList {
        wallet_id: VIZOR_WALLET_ID.to_owned(),
        chain_id: CHAIN_ID.to_owned(),
        version,
        issued_at: ISSUED_AT,
        delegates: registry()[..3].iter().map(row).collect(),
    }
}

/// `list` as the admin UI publishes it, signed by `signer` under `key_id`.
fn list_document(list: &WalletList, signer: &SigningKey, key_id: &str) -> Vec<u8> {
    let payload = list.payload().unwrap();
    let rows: Vec<Value> = list
        .delegates
        .iter()
        .map(|row| {
            json!({
                "index": row.index,
                "handle": row.handle,
                "address": row.address,
                "name": row.name,
            })
        })
        .collect();
    json!({
        "format": "zcash-vote-wallet-list/v1",
        "wallet_id": list.wallet_id,
        "chain_id": list.chain_id,
        "version": list.version,
        "issued_at": list.issued_at,
        "delegates": rows,
        "signatures": [{
            "key_id": key_id,
            "alg": "ed25519",
            "sig": BASE64.encode(signer.sign(&payload).to_bytes()),
        }],
    })
    .to_string()
    .into_bytes()
}

/// Version `version` of Vizor's list, signed by the pinned key.
fn signed_list(version: u64) -> Vec<u8> {
    list_document(&wallet_list(version), &list_signer(), LIST_KEY_ID)
}

/// [`proxy_browse`] over [`registry`] and version 1 of Vizor's list.
fn browse() -> ProxyDelegateBrowse {
    pin_regtest();
    proxy_browse(NETWORK.to_owned(), cache_json(), Some(signed_list(1))).unwrap()
}

/// [`search_proxy_delegates`] for `query` over what [`browse`] reads.
fn search(query: &str) -> Vec<ProxyDelegateListing> {
    pin_regtest();
    search_proxy_delegates(
        NETWORK.to_owned(),
        cache_json(),
        Some(signed_list(1)),
        query.to_owned(),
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
    assert!(proxy_browse(NETWORK.to_owned(), other, Some(signed_list(1))).is_err());
}

#[test]
fn the_newest_pinned_wallet_list_is_kept() {
    pin_regtest();
    let resolve = |document: Vec<u8>, stored: Option<Vec<u8>>| {
        resolve_proxy_wallet_list(NETWORK.to_owned(), document, stored).unwrap()
    };
    let first = resolve(signed_list(1), None);
    assert_eq!(
        (first.update, first.newest_version),
        (WalletListUpdate::Adopted, Some(1))
    );
    let older = resolve(signed_list(1), Some(signed_list(2)));
    assert_eq!(
        (older.update, older.document_version, older.newest_version),
        (WalletListUpdate::Older, Some(1), Some(2))
    );
    // Another key's signature never counts, even under the pinned key id.
    let forged = resolve(
        list_document(&wallet_list(3), &SigningKey::from([8; 32]), LIST_KEY_ID),
        Some(signed_list(2)),
    );
    assert_eq!(
        (
            forged.update,
            forged.newest_version,
            forged.rejection.as_deref()
        ),
        (
            WalletListUpdate::Rejected,
            Some(2),
            Some("NoPinnedSignature")
        )
    );
    // A stored list that no longer verifies counts as none.
    let replaced = resolve(signed_list(1), Some(b"{}".to_vec()));
    assert_eq!(replaced.update, WalletListUpdate::Adopted);
}

#[test]
fn mainnet_and_testnet_pin_only_their_compiled_keys() {
    pin_regtest();
    for (network, (key_id, _)) in [("main", MAIN_LIST_KEY), ("test", STAGE_LIST_KEY)] {
        let pin = wallet_list_pin(network).unwrap();
        assert_eq!(pin.wallet_id, "vizor");
        assert_eq!(pin.keys.len(), 1);
        assert_eq!(pin.keys[0].key_id, key_id);
        // The regtest harness's key never signs a public network's list.
        let mut list = wallet_list(1);
        list.chain_id = pin.chain_id.clone();
        let resolution = resolve_proxy_wallet_list(
            network.to_owned(),
            list_document(&list, &list_signer(), key_id),
            None,
        )
        .unwrap();
        assert_eq!(resolution.update, WalletListUpdate::Rejected, "{network}");
    }
    assert_eq!(wallet_list_pin("main").unwrap().chain_id, "zvote-1");
    assert_eq!(wallet_list_pin("test").unwrap().chain_id, "svote-1");
    assert!(configure_regtest_wallet_list_key(
        LIST_KEY_ID.to_owned(),
        BASE64.encode(SigningKey::from([8; 32]).verification_key().to_bytes()),
    )
    .is_err());
}

#[test]
fn browse_and_search_read_the_stored_cache_and_list() {
    let browse = browse();
    assert!(!browse.list_unavailable);
    assert_eq!(
        browse
            .listed
            .iter()
            .map(|listing| (listing.index, listing.status))
            .collect::<Vec<_>>(),
        [
            (1, DelegateEntryStatus::Active),
            (2, DelegateEntryStatus::Suspended),
            (3, DelegateEntryStatus::Retired),
        ]
    );
    let alice = &browse.listed[0];
    assert!(alice.reviewed);
    assert_eq!(alice.display_name.as_deref(), Some("Delegate 1"));
    assert_eq!(alice.address, address(1).encode());
    assert_eq!(alice.fingerprint, address(1).fingerprint().to_string());
    assert_eq!(search("alice"), std::slice::from_ref(alice));
}

#[test]
fn paste_finds_a_delegate_or_says_why_not() {
    pin_regtest();
    let lookup = |text: String| {
        lookup_proxy_delegate(NETWORK.to_owned(), cache_json(), Some(signed_list(1)), text)
            .unwrap()
    };
    let found = lookup(format!(
        "Delegate to me: {} #shieldedvote",
        address(1).encode()
    ));
    assert_eq!(found.kind, DelegateLookupKind::Found);
    let listing = found.listing.unwrap();
    assert_eq!((listing.index, listing.handle.as_str()), (1, "alice"));
    let unrecognized = lookup("hello".to_owned());
    assert_eq!(
        (unrecognized.kind, unrecognized.listing),
        (DelegateLookupKind::Unrecognized, None)
    );
    let not_found = lookup(address(99).encode());
    assert_eq!(
        (not_found.kind, not_found.listing),
        (DelegateLookupKind::NotFound, None)
    );
}

#[test]
fn the_pre_proving_check_proves_each_chosen_entry_once() {
    let alice = choice(&browse().listed[0]);
    let request = ProxyAllocationRequest {
        round_id: ROUND_ID.to_owned(),
        choices: vec![alice.clone(), alice, choice(&search("dave")[0])],
    };
    assert_eq!(
        proxy_registry_entry_keys(request.clone()).unwrap(),
        ["1a0100000001", "1a0100000015"]
    );
    // Evidence the bundled anchor never signed proves nothing.
    let refused = check_proxy_delegates(
        NETWORK.to_owned(),
        Some(signed_list(1)),
        request,
        "{}".to_owned(),
        ISSUED_AT as i64,
    )
    .unwrap_err();
    assert_eq!(refused.kind, ProxyDelegationErrorKind::CannotVerify);
}
