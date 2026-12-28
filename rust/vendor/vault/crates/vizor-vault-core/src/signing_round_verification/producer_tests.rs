//! Public synthetic producer facts, never production custody material.
#[path = "../../../test-support/domain_vector.rs"]
mod domain_vector;
#[path = "../../../test-support/linked_parent.rs"]
mod linked_parent;
use super::*;
use pczt::Pczt;
use serde_with::{As, Same};
use sha2::{Digest, Sha256};
use std::{collections::BTreeMap, path::Path};
use vizor_vault_protocol::{
    Message, MessageKind, RequestId, SigningRequest, logical_manifest::LogicalOperationId,
    signing_round::SigningRoundRequestChild,
};
fn limits() -> SigningRoundLimits {
    SigningRoundLimits::for_signing_request().unwrap()
}
fn account(path: &Path) -> SigningAccountContext {
    let Message::AccountExport(e) =
        Message::decode_for_kind(MessageKind::Account, &std::fs::read(path).unwrap()).unwrap()
    else {
        panic!("public account")
    };
    SigningAccountContext::from_account_export(&e).unwrap()
}
#[test]
fn canonical_payment_requests_verify_the_exact_recorded_responses() {
    let root = Path::new(env!("CARGO_MANIFEST_DIR")).join("../../fixtures/signing-round-v1");
    let mut count = 0;
    for network in ["mainnet", "testnet"] {
        for case in [
            "base-ordinary-ironwood",
            "base-independent-two-round",
            "base-owned-transparent-two-round",
            "nfkd-hidden-owned-transparent-two-round",
        ] {
            let path = root.join(network).join(case);
            let c = account(&path.join("account-export.pb"));
            for index in 0..if case == "base-ordinary-ironwood" {
                1
            } else {
                2
            } {
                let req = SigningRoundRequest::decode(
                    &std::fs::read(path.join(format!("rounds/{index:03}-request.pb"))).unwrap(),
                )
                .unwrap();
                let p = prepare_request(
                    &c,
                    SpendPolicy::provisional(req.network()),
                    req.clone(),
                    limits(),
                )
                .unwrap();
                let expected: serde_json::Value = serde_json::from_slice(
                    &std::fs::read(path.join(format!("rounds/{index:03}-review.json"))).unwrap(),
                )
                .unwrap();
                let expected_pools = expected["pools"]
                    .as_array()
                    .unwrap()
                    .iter()
                    .map(|pool| {
                        (
                            match pool["pool"].as_str().unwrap() {
                                "transparent" => 1,
                                "orchard" => 3,
                                "ironwood" => 4,
                                _ => panic!("retained fixture pool"),
                            },
                            pool["inputZat"].as_u64().unwrap(),
                            pool["ownedOutputZat"].as_u64().unwrap(),
                            pool["externalOutputZat"].as_u64().unwrap(),
                            pool["netZat"].as_str().unwrap(),
                        )
                    })
                    .collect::<Vec<_>>();
                assert_eq!(
                    review_snapshot(p.review()),
                    expected_snapshot(
                        &expected_pools,
                        expected["feeZat"].as_u64().unwrap(),
                        expected["totalLeavingZat"].as_u64().unwrap(),
                        false,
                        &[false],
                        &[]
                    )
                );
                // Each capture is an independent request. A prior payment does
                // not supply verified intermediates to the next review.
                assert!(
                    expected["verifiedIntermediates"]
                        .as_array()
                        .unwrap()
                        .is_empty()
                );
                assert!(expected["requestDigest"] == hex(req.round_digest().as_bytes()));
                assert!(expected["aggregateReviewBinding"] == hex(p.review().binding().as_bytes()));
                let encoded =
                    std::fs::read(path.join(format!("rounds/{index:03}-response.pb"))).unwrap();
                let projected = p
                    .response_projection(
                        vizor_vault_protocol::signing_limits::RESPONSE_FRAGMENT_BYTES,
                    )
                    .unwrap();
                assert_eq!(projected.canonical_bytes(), encoded.len());
                p.verify_response(&encoded).unwrap();
                count += 1;
            }
        }
    }
    assert_eq!(count, 14);
}
#[test]
fn linked_producers_derive_current_edges_and_reject_signature_or_review_rebinding() {
    let root =
        Path::new(env!("CARGO_MANIFEST_DIR")).join("../../fixtures/transparent-tex-operations");
    for (network, parent) in [
        ("mainnet", "transparent"),
        ("testnet", "transparent"),
        ("testnet", "shielded"),
    ] {
        let path = root.join(format!("linked-ordinary-{parent}-parent-{network}"));
        let c = account(&path.join("account.pb"));
        let req =
            SigningRoundRequest::decode(&std::fs::read(path.join("request.pb")).unwrap()).unwrap();
        let policy = SpendPolicy::provisional(req.network());
        assert!(prepare_request(&c, policy, req.clone(), limits()).is_err());
        let captured = std::fs::read(path.join("response.pb")).unwrap();
        let response = SigningRoundResponse::decode(&captured).unwrap();
        response
            .verify_binding(&req, response.aggregate_review_hash())
            .unwrap();
        assert!(response.sapling_proof_keys().is_empty());

        // Declaring the previously missing recipient changes the exact PCZT.
        // The old response must fail even though consensus effects stay fixed.
        let req = linked_parent::declare_parent(req);
        let p = prepare_request(&c, policy, req.clone(), limits()).unwrap();
        assert_eq!(p.review().verified_intermediates().len(), 1);
        let review = ReviewHash::new(*p.review().binding().as_bytes());
        assert_eq!(
            p.verify_response(&captured).err(),
            Some(SigningRoundVerificationError::Binding)
        );

        // Exercise the same signatures against the approved declaration.
        let declared =
            SigningRoundResponse::new(&req, review, response.children().to_vec()).unwrap();
        prepare_request(&c, policy, req.clone(), limits())
            .unwrap()
            .verify_response(&declared.encode_sensitive().unwrap())
            .unwrap();
        let p = prepare_request(&c, policy, req.clone(), limits()).unwrap();
        let wrong =
            SigningRoundResponse::new(&req, ReviewHash::new([0; 32]), response.children().to_vec())
                .unwrap()
                .encode()
                .unwrap();
        assert_eq!(
            p.verify_response(&wrong).err(),
            Some(SigningRoundVerificationError::Binding)
        );
        let p = prepare_request(&c, policy, req.clone(), limits()).unwrap();
        let mut items = response.children().to_vec();
        let mut signatures = items[0].signatures().to_vec();
        signatures[0].signature[0] ^= 1;
        items[0] = SigningRoundResponseItem::new(signatures);
        let wrong = SigningRoundResponse::new(
            &req,
            ReviewHash::new(*p.review().binding().as_bytes()),
            items,
        )
        .unwrap()
        .encode()
        .unwrap();
        assert_eq!(
            p.verify_response(&wrong).err(),
            Some(SigningRoundVerificationError::Signature)
        );
    }
}

#[derive(serde::Deserialize, serde::Serialize)]
struct TransparentBundleWire {
    inputs: Vec<TransparentInputWire>,
    #[serde(rename = "outputs")]
    _outputs: Vec<TransparentOutputWire>,
}

#[derive(serde::Deserialize, serde::Serialize)]
struct TransparentInputWire {
    prevout_txid: [u8; 32],
    prevout_index: u32,
    sequence: Option<u32>,
    required_time_lock_time: Option<u32>,
    required_height_lock_time: Option<u32>,
    script_sig: Option<Vec<u8>>,
    value: u64,
    script_pubkey: Vec<u8>,
    redeem_script: Option<Vec<u8>>,
    #[serde(with = "As::<BTreeMap<[Same; 33], Same>>")]
    partial_signatures: BTreeMap<[u8; 33], Vec<u8>>,
    sighash_type: u8,
    #[serde(with = "As::<BTreeMap<[Same; 33], Same>>")]
    bip32_derivation: BTreeMap<[u8; 33], Zip32Wire>,
    ripemd160_preimages: BTreeMap<[u8; 20], Vec<u8>>,
    sha256_preimages: BTreeMap<[u8; 32], Vec<u8>>,
    hash160_preimages: BTreeMap<[u8; 20], Vec<u8>>,
    hash256_preimages: BTreeMap<[u8; 32], Vec<u8>>,
    #[serde(rename = "proprietary")]
    _proprietary: BTreeMap<String, Vec<u8>>,
}

#[derive(serde::Deserialize, serde::Serialize)]
struct TransparentOutputWire {
    value: u64,
    script_pubkey: Vec<u8>,
    redeem_script: Option<Vec<u8>>,
    #[serde(with = "As::<BTreeMap<[Same; 33], Same>>")]
    bip32_derivation: BTreeMap<[u8; 33], Zip32Wire>,
    #[serde(rename = "user_address")]
    _user_address: Option<String>,
    #[serde(rename = "proprietary")]
    _proprietary: BTreeMap<String, Vec<u8>>,
}

#[derive(serde::Deserialize, serde::Serialize)]
struct Zip32Wire {
    seed_fingerprint: [u8; 32],
    derivation_path: Vec<u32>,
}

fn replace_transparent(pczt: &Pczt, wire: &TransparentBundleWire) -> Pczt {
    let original = pczt.clone().serialize().unwrap();
    let before = postcard::to_allocvec(pczt.transparent()).unwrap();
    let start = 9 + postcard::to_allocvec(pczt.global()).unwrap().len();
    assert_eq!(original[start - 1], 1);
    assert_eq!(&original[start..start + before.len()], before);
    let mut modified = original[..start].to_vec();
    modified.extend(postcard::to_allocvec(wire).unwrap());
    // New transparent-only synthetic transactions, with no copied shielded
    // padding signatures whose old sighash would no longer bind these effects.
    // V2 represents the three absent shielded bundles as None.
    modified.extend_from_slice(&[0, 0, 0]);
    Pczt::parse(&modified).unwrap()
}
fn wire(pczt: &Pczt) -> TransparentBundleWire {
    postcard::from_bytes(&postcard::to_allocvec(pczt.transparent()).unwrap()).unwrap()
}
fn flag_producer(return_to_account: bool) -> (SigningAccountContext, SigningRoundRequest) {
    use transparent::{
        address::TransparentAddress,
        keys::{AccountPubKey, NonHardenedChildIndex, TransparentKeyScope},
    };
    use zcash_script::script::Evaluable;
    let root = Path::new(env!("CARGO_MANIFEST_DIR")).join(
        "../../fixtures/transparent-tex-operations/linked-ordinary-transparent-parent-testnet",
    );
    let c = account(&root.join("account.pb"));
    let export = c.account_export();
    let pubkey = AccountPubKey::deserialize(&c.transparent_context().serialized_account_pubkey())
        .unwrap()
        .derive_address_pubkey(
            TransparentKeyScope::INTERNAL,
            NonHardenedChildIndex::from_index(1001).unwrap(),
        )
        .unwrap()
        .serialize();
    let script =
        TransparentAddress::from_pubkey(&secp256k1::PublicKey::from_slice(&pubkey).unwrap())
            .script()
            .to_bytes();
    let derivation = || Zip32Wire {
        seed_fingerprint: c.transparent_context().seed_fingerprint(),
        derivation_path: vec![44 | (1 << 31), 1 | (1 << 31), 1 << 31, 1, 1001],
    };
    let parent = Pczt::parse(&std::fs::read(root.join("parent.pczt")).unwrap()).unwrap();
    let mut w = wire(&parent);
    // The retained child spends the parent's first transparent output. Replace
    // that output with a real selected-account Internal/1001 key and script.
    w._outputs[0].script_pubkey = script.clone();
    w._outputs[0].bip32_derivation.clear();
    w._outputs[0].bip32_derivation.insert(pubkey, derivation());
    w._outputs[0]._user_address = None;
    let parent = replace_transparent(&parent, &w);
    let effect = crate::transaction_effect_hash(parent.clone()).unwrap();
    let child = Pczt::parse(&std::fs::read(root.join("child.pczt")).unwrap()).unwrap();
    let mut w = wire(&child);
    w.inputs[0].prevout_txid = effect;
    w.inputs[0].script_pubkey = script;
    w.inputs[0].bip32_derivation.clear();
    w.inputs[0].bip32_derivation.insert(pubkey, derivation());
    if return_to_account {
        let receiving =
            AccountPubKey::deserialize(&c.transparent_context().serialized_account_pubkey())
                .unwrap()
                .derive_address_pubkey(
                    TransparentKeyScope::EXTERNAL,
                    NonHardenedChildIndex::from_index(1).unwrap(),
                )
                .unwrap();
        let mut path = derivation();
        path.derivation_path[3..].copy_from_slice(&[0, 1]);
        let output = &mut w._outputs[0];
        output.script_pubkey = TransparentAddress::from_pubkey(&receiving)
            .script()
            .to_bytes();
        output.bip32_derivation.clear();
        output.bip32_derivation.insert(receiving.serialize(), path);
        output._user_address = None;
    }
    let child = replace_transparent(&child, &w);
    let children = [parent, child]
        .into_iter()
        .enumerate()
        .map(|(i, p)| {
            SigningRoundRequestChild::new(
                i as u32,
                SigningRequest::new(
                    RequestId::new([i as u8 + 1; 32]),
                    export.network,
                    export.account_commitment,
                    p.serialize().unwrap(),
                )
                .unwrap(),
            )
        })
        .collect();
    let req = SigningRoundRequest::new(
        LogicalOperationId::new([0x92; 32]),
        export.network,
        export.account_commitment,
        children,
    )
    .unwrap();
    (c, req)
}
#[test]
fn a_child_returning_funds_to_the_account_keeps_the_parent_warning() {
    let (c, req) = flag_producer(true);
    let prepared =
        prepare_request(&c, SpendPolicy::provisional(req.network()), req, limits()).unwrap();
    assert!(prepared.review().member_change_index_reviews()[0].unusual());
    assert!(prepared.review().change_index_unusual());
}

#[test]
fn real_linked_producer_retains_raw_true_and_binds_terminal_false() {
    let (c, req) = flag_producer(false);
    for child in req.children() {
        if let Err(error) =
            ValidatedMember::validate(&c, SpendPolicy::provisional(req.network()), child.request())
        {
            match error {
                MemberError::Spend(e) => panic!("synthetic member {}: {e:?}", child.ordinal()),
                MemberError::Voting(e) => panic!("synthetic vote: {e:?}"),
            }
        }
    }
    let p = prepare_request(
        &c,
        SpendPolicy::provisional(req.network()),
        req.clone(),
        limits(),
    )
    .unwrap();
    assert!(
        p.state.members[0]
            .review()
            .payment()
            .unwrap()
            .change_index_unusual
    );
    assert!(!p.review().member_change_index_reviews()[0].unusual());
    assert!(!p.review().change_index_unusual());
    assert_eq!(p.review().verified_intermediates().len(), 1);
    let parent_only = SigningRoundRequest::new(
        LogicalOperationId::new([0x93; 32]),
        req.network(),
        req.account_commitment(),
        vec![req.children()[0].clone()],
    )
    .unwrap();
    let alone = prepare_request(
        &c,
        SpendPolicy::provisional(req.network()),
        parent_only,
        limits(),
    )
    .unwrap();
    assert!(alone.review().member_change_index_reviews()[0].unusual());
    assert!(alone.review().change_index_unusual());
    assert!(alone.review().verified_intermediates().is_empty());
    assert_eq!(
        review_snapshot(p.review()),
        expected_snapshot(
            &[
                (1, 360000, 110000, 100000, "250000"),
                (3, 0, 0, 0, "0"),
                (4, 0, 0, 0, "0")
            ],
            150000,
            250000,
            true,
            &[false, false],
            &[(0, 1, 0, 110000)]
        )
    );
    assert_eq!(
        review_snapshot(alone.review()),
        expected_snapshot(
            &[
                (1, 250000, 110000, 0, "140000"),
                (3, 0, 0, 0, "0"),
                (4, 0, 0, 0, "0")
            ],
            140000,
            140000,
            true,
            &[true],
            &[]
        )
    );
    let child_only = prepare_request(
        &c,
        SpendPolicy::provisional(req.network()),
        independent_children(&req, &req.children()[1..], 0x94),
        limits(),
    )
    .unwrap();
    assert_eq!(
        review_snapshot(child_only.review()),
        expected_snapshot(
            &[
                (1, 110000, 0, 100000, "110000"),
                (3, 0, 0, 0, "0"),
                (4, 0, 0, 0, "0")
            ],
            10000,
            110000,
            false,
            &[false],
            &[]
        )
    );

    let refs = p
        .state
        .members
        .iter()
        .enumerate()
        .map(|(i, m)| (i as u32, SigningMemberRef::from(m)))
        .collect::<Vec<_>>();
    let preimage = super::review_binding::test_preimage(&req, &refs, p.review());
    let mut hash = Sha256::new();
    hash.update(vizor_vault_protocol::hash_domains::INDEPENDENT_REVIEW);
    hash.update(&preimage);
    assert_eq!(
        *p.review().binding().as_bytes(),
        <[u8; 32]>::from(hash.finalize())
    );
    let vector = serde_json::json!({"request":hex(&req.encode().unwrap()),"hreq":hex(req.round_digest().as_bytes()),"review_preimage":hex(&preimage),"hreview":hex(p.review().binding().as_bytes()),"member0_review_hash":hex(p.state.members[0].review_hash().as_bytes()),"raw":true,"terminal":false,"aggregate":false});
    domain_vector::assert_vector(
        "independent-request-differing-flags.json",
        (serde_json::to_string_pretty(&vector).unwrap() + "\n").as_bytes(),
    );
    let mut state = p.state;
    state.review.member_change_index_reviews[0].unusual = true;
    let refs = state
        .members
        .iter()
        .enumerate()
        .map(|(i, m)| (i as u32, SigningMemberRef::from(m)))
        .collect::<Vec<_>>();
    let wrong =
        independent_review_binding(&req, &refs, &state.review, limits().max_review_bytes).unwrap();
    assert_ne!(wrong, state.review.binding());
    let items = state
        .members
        .iter()
        .map(|m| {
            SigningRoundResponseItem::new(
                m.required_signatures()
                    .iter()
                    .map(|s| ActionSignature {
                        pool: s.pool.into(),
                        action_index: s.action_index,
                        signature: [0; 64].into(),
                    })
                    .collect(),
            )
        })
        .collect();
    let response = SigningRoundResponse::new(&req, ReviewHash::new(*wrong.as_bytes()), items)
        .unwrap()
        .encode()
        .unwrap();
    let fresh =
        prepare_request(&c, SpendPolicy::provisional(req.network()), req, limits()).unwrap();
    assert_eq!(
        fresh.verify_response(&response).err(),
        Some(SigningRoundVerificationError::Binding)
    );
}
fn hex(bytes: &[u8]) -> String {
    bytes.iter().map(|b| format!("{b:02x}")).collect()
}

fn independent_children(
    request: &SigningRoundRequest,
    children: &[SigningRoundRequestChild],
    id: u8,
) -> SigningRoundRequest {
    SigningRoundRequest::new(
        LogicalOperationId::new([id; 32]),
        request.network(),
        request.account_commitment(),
        children
            .iter()
            .enumerate()
            .map(|(i, c)| SigningRoundRequestChild::new(i as u32, c.request().clone()))
            .collect(),
    )
    .unwrap()
}
fn review_snapshot(r: &SigningRoundReview) -> serde_json::Value {
    serde_json::json!({
        "pools":r.pools().iter().map(|p|(p.pool() as u8,p.input_zat(),p.owned_output_zat(),p.external_output_zat(),p.net_zat().to_string())).collect::<Vec<_>>(),
        "fee":r.fee_zat(),"fee_warning":r.fee_above_standard(),"leaving":r.total_leaving_zat(),"change":r.change_index_unusual(),
        "flags":r.member_change_index_reviews().iter().map(|f|(f.ordinal(),f.unusual())).collect::<Vec<_>>(),
        "edges":r.verified_intermediates().iter().map(|e|(e.parent_ordinal(),e.pool() as u8,e.action_index(),e.value_zat())).collect::<Vec<_>>()
    })
}
#[test]
fn migration_and_tex_linked_and_split_expected_review_comparison() {
    let root = Path::new(env!("CARGO_MANIFEST_DIR")).join("../../fixtures");
    for (network, parent) in [
        ("mainnet", "transparent"),
        ("testnet", "transparent"),
        ("testnet", "shielded"),
    ] {
        let path = root
            .join("transparent-tex-operations")
            .join(format!("linked-ordinary-{parent}-parent-{network}"));
        let context = account(&path.join("account.pb"));
        let request =
            SigningRoundRequest::decode(&std::fs::read(path.join("request.pb")).unwrap()).unwrap();
        let request = linked_parent::declare_parent(request);
        let combined = prepare_request(
            &context,
            SpendPolicy::provisional(request.network()),
            request.clone(),
            limits(),
        )
        .unwrap();
        let split = request
            .children()
            .iter()
            .enumerate()
            .map(|(i, child)| {
                prepare_request(
                    &context,
                    SpendPolicy::provisional(request.network()),
                    independent_children(&request, std::slice::from_ref(child), 0xa2 + i as u8),
                    limits(),
                )
                .unwrap()
            })
            .collect::<Vec<_>>();
        let linked_pools = if parent == "transparent" {
            vec![
                (1, 360000, 110000, 100000, "250000"),
                (3, 0, 0, 0, "0"),
                (4, 0, 125000, 0, "-125000"),
            ]
        } else {
            vec![
                (1, 110000, 110000, 100000, "0"),
                (3, 0, 0, 0, "0"),
                (4, 250000, 125000, 0, "125000"),
            ]
        };
        let parent_pools = if parent == "transparent" {
            vec![
                (1, 250000, 0, 110000, "250000"),
                (3, 0, 0, 0, "0"),
                (4, 0, 125000, 0, "-125000"),
            ]
        } else {
            vec![
                (1, 0, 0, 110000, "0"),
                (3, 0, 0, 0, "0"),
                (4, 250000, 125000, 0, "125000"),
            ]
        };
        assert_eq!(
            review_snapshot(combined.review()),
            expected_snapshot(
                &linked_pools,
                25000,
                125000,
                false,
                &[false, false],
                &[(0, 1, 0, 110000)]
            )
        );
        assert_eq!(
            review_snapshot(split[0].review()),
            expected_snapshot(&parent_pools, 15000, 125000, false, &[false], &[])
        );
        assert_eq!(
            review_snapshot(split[1].review()),
            expected_snapshot(
                &[
                    (1, 110000, 0, 100000, "110000"),
                    (3, 0, 0, 0, "0"),
                    (4, 0, 0, 0, "0")
                ],
                10000,
                110000,
                false,
                &[false],
                &[]
            )
        );
        // Before/same-request: the verified 110000 intermediate is owned.
        // After splitting: it is a displayed external parent output, with no
        // claim that this Vault has approved any future consumption. Adding
        // separately displayed leaving amounts therefore counts that transfer.
        assert_eq!(
            split
                .iter()
                .map(|p| p.review().total_leaving_zat())
                .sum::<u64>(),
            235000
        );
        assert_eq!(combined.review().total_leaving_zat(), 125000);
    }
    for case in ["consolidation", "direct-canonical"] {
        let path = root.join("approved-schedule-producer").join(case);
        let context = account(&path.join("account-export.pb"));
        let manifest: serde_json::Value =
            serde_json::from_slice(&std::fs::read(path.join("manifest.json")).unwrap()).unwrap();
        let children = manifest["nodes"]
            .as_array()
            .unwrap()
            .iter()
            .enumerate()
            .map(|(i, n)| {
                SigningRoundRequestChild::new(
                    i as u32,
                    SigningRequest::new(
                        RequestId::new([i as u8 + 1; 32]),
                        context.account_export().network,
                        context.account_export().account_commitment,
                        std::fs::read(path.join(n["compact"]["path"].as_str().unwrap())).unwrap(),
                    )
                    .unwrap(),
                )
            })
            .collect();
        let request = SigningRoundRequest::new(
            LogicalOperationId::new([0xb1; 32]),
            context.account_export().network,
            context.account_export().account_commitment,
            children,
        )
        .unwrap();
        let combined = prepare_request(
            &context,
            SpendPolicy::provisional(request.network()),
            request.clone(),
            limits(),
        )
        .unwrap();
        let split = request
            .children()
            .iter()
            .enumerate()
            .map(|(i, child)| {
                prepare_request(
                    &context,
                    SpendPolicy::provisional(request.network()),
                    independent_children(&request, std::slice::from_ref(child), 0xb2 + i as u8),
                    limits(),
                )
                .unwrap()
            })
            .collect::<Vec<_>>();
        let final_migration = expected_snapshot(
            &[
                (1, 0, 0, 0, "0"),
                (3, 1015000, 0, 0, "1015000"),
                (4, 0, 1000000, 0, "-1000000"),
            ],
            15000,
            15000,
            false,
            &[false],
            &[],
        );
        if case == "consolidation" {
            assert_eq!(
                review_snapshot(combined.review()),
                expected_snapshot(
                    &[
                        (1, 0, 0, 0, "0"),
                        (3, 3935000, 2760000, 0, "1175000"),
                        (4, 0, 1000000, 0, "-1000000")
                    ],
                    175000,
                    175000,
                    false,
                    &[false, false, false],
                    &[(0, 3, 15, 1420000), (1, 3, 8, 1015000)]
                )
            );
            assert_eq!(
                review_snapshot(split[0].review()),
                expected_snapshot(
                    &[
                        (1, 0, 0, 0, "0"),
                        (3, 1500000, 1420000, 0, "80000"),
                        (4, 0, 0, 0, "0")
                    ],
                    80000,
                    80000,
                    false,
                    &[false],
                    &[]
                )
            );
            assert_eq!(
                review_snapshot(split[1].review()),
                expected_snapshot(
                    &[
                        (1, 0, 0, 0, "0"),
                        (3, 1420000, 1340000, 0, "80000"),
                        (4, 0, 0, 0, "0")
                    ],
                    80000,
                    80000,
                    false,
                    &[false],
                    &[]
                )
            );
            assert_eq!(review_snapshot(split[2].review()), final_migration);
            assert_eq!(
                split
                    .iter()
                    .map(|p| p.review().total_leaving_zat())
                    .sum::<u64>(),
                175000
            );
        } else {
            assert_eq!(review_snapshot(combined.review()), final_migration);
            assert_eq!(review_snapshot(split[0].review()), final_migration);
        }
        // Independent source oracle: parse producer PCZTs through the upstream
        // typed verifier, without using this candidate's aggregate/Hreview.
        for (index, child) in request.children().iter().enumerate() {
            let expected = if case == "consolidation" {
                [
                    (1500000, 1420000, 0),
                    (1420000, 1340000, 0),
                    (1015000, 0, 1000000),
                ][index]
            } else {
                (1015000, 0, 1000000)
            };
            pczt::roles::verifier::Verifier::new(Pczt::parse(child.request().pczt()).unwrap())
                .with_orchard::<String, _>(|bundle| {
                    assert_eq!(
                        bundle
                            .actions()
                            .iter()
                            .map(|a| a.spend().value().unwrap().inner())
                            .sum::<u64>(),
                        expected.0
                    );
                    assert_eq!(
                        bundle
                            .actions()
                            .iter()
                            .map(|a| a.output().value().unwrap().inner())
                            .sum::<u64>(),
                        expected.1
                    );
                    Ok(())
                })
                .unwrap()
                .with_ironwood::<String, _>(|bundle| {
                    assert_eq!(
                        bundle
                            .actions()
                            .iter()
                            .map(|a| a.output().value().unwrap().inner())
                            .sum::<u64>(),
                        expected.2
                    );
                    Ok(())
                })
                .unwrap();
        }
    }
}

type PoolSnapshot<'a> = (u8, u64, u64, u64, &'a str);
fn expected_snapshot(
    pools: &[PoolSnapshot<'_>],
    fee: u64,
    leaving: u64,
    fee_warning: bool,
    flags: &[bool],
    edges: &[(u32, u8, u32, u64)],
) -> serde_json::Value {
    serde_json::json!({"pools":pools,"fee":fee,"leaving":leaving,"fee_warning":fee_warning,"change":flags.iter().any(|f|*f),"flags":flags.iter().enumerate().map(|(i,f)|(i as u32,*f)).collect::<Vec<_>>(),"edges":edges})
}

#[test]
fn small_parallel_members_report_the_first_wire_error() {
    let root = Path::new(env!("CARGO_MANIFEST_DIR"))
        .join("../../fixtures/signing-round-v1/testnet/base-ordinary-ironwood");
    let context = account(&root.join("account-export.pb"));
    let export = context.account_export();
    let mut policy = SpendPolicy::provisional(export.network);
    policy.max_signer_pczt_bytes = 32;
    let child = |ordinal, bytes| {
        SigningRoundRequestChild::new(
            ordinal,
            SigningRequest::new(
                RequestId::new([ordinal as u8 + 1; 32]),
                export.network,
                export.account_commitment,
                vec![0u8; bytes],
            )
            .unwrap(),
        )
    };
    for (first, second, error) in [
        (33, 1, SigningRoundPrepareError::ResourceLimit),
        (1, 33, SigningRoundPrepareError::Validation),
    ] {
        let request = SigningRoundRequest::new(
            LogicalOperationId::new([7; 32]),
            export.network,
            export.account_commitment,
            vec![child(0, first), child(1, second)],
        )
        .unwrap();
        assert_eq!(
            prepare_request(&context, policy, request, limits()).err(),
            Some(error)
        );
    }
}
