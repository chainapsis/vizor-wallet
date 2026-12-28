use super::*;

use std::path::{Path, PathBuf};

use sha2::{Digest as _, Sha256};
use vizor_vault_protocol::{
    Message, MessageKind, NetworkId, PoolId, RequestId, ReviewHash, SigningRequest,
    logical_manifest::LogicalOperationId,
    signing_round::{SigningRoundRequest, SigningRoundRequestChild},
};

use crate::{
    native_vault::VaultDraft, native_vault::VaultMaterial,
    native_vault::process_viewing_identity_from_raw_seed_for_test, spend::bundle_sign_observer,
    spend::reset_bundle_sign_observer,
};
use vizor_vault_core::{spend::ReviewPool, spend::SpendPolicy};

// Gift-card funding uses the ordinary shielded payment request. Strip only
// account spends, preserving the random keys on signed padding.
#[test]
fn ordinary_and_gift_card_requests_round_trip_without_account_viewing_keys() {
    use pczt::roles::redactor::Redactor;
    let network = NetworkId::Testnet;
    let material = public_vault(network);
    let identity = material.process_viewing_identity().unwrap();
    let account = identity.signing_account();
    let fvk = account.account_context().orchard_fvk_bytes();
    let policy = SpendPolicy::provisional(network);
    for name in ["testnet-ordinary", "testnet-maximum-no-change"] {
        let root = fixture_root().join("native-producer-roundtrip").join(name);
        let original =
            SigningRoundRequest::decode(&std::fs::read(root.join("request.pb")).unwrap()).unwrap();
        let child = original.children()[0].request();
        let pczt = pczt::Pczt::parse(child.pczt()).unwrap();
        let own = |bundle: &pczt::orchard::Bundle| {
            bundle
                .actions()
                .iter()
                .enumerate()
                .filter_map(|(index, action)| {
                    action.spend().spend_auth_sig().is_none().then_some(index)
                })
                .collect::<Vec<_>>()
        };
        let orchard = own(pczt.orchard());
        let ironwood = own(pczt.ironwood());
        assert!(!orchard.is_empty() || !ironwood.is_empty());
        let compact = Redactor::new(pczt)
            .redact_orchard_with(|mut b| {
                for i in orchard {
                    b.redact_action(i, |mut a| a.clear_spend_fvk());
                }
            })
            .redact_ironwood_with(|mut b| {
                for i in ironwood {
                    b.redact_action(i, |mut a| a.clear_spend_fvk());
                }
            })
            .finish()
            .serialize()
            .unwrap();
        let request = one_member_round(
            SigningRequest::new(child.request_id, network, child.account_commitment, compact)
                .unwrap(),
        );
        let wire = request.encode().unwrap();
        for part in [&fvk[..], &fvk[32..64], &fvk[64..]] {
            assert!(!wire.windows(part.len()).any(|w| w == part));
        }
        let round = SigningRoundRequest::decode(&wire).unwrap();
        let peer = vizor_vault_core::signing_round_verification::prepare_request(
            account,
            policy,
            round.clone(),
            limits(),
        )
        .unwrap();
        let prepared = identity
            .prepare_signing_request(policy, round, limits())
            .unwrap();
        let completed = assert_complete_response(public_vault(network), prepared);
        peer.verify_response(completed.canonical_response())
            .unwrap();
    }
}

#[test]
fn shielded_complete_zero_display_fact_binds_the_independent_review() {
    let identity =
        process_viewing_identity_from_raw_seed_for_test(NetworkId::Testnet, &[0; 32]).unwrap();
    let account = identity.signing_account().account_export();
    let pczt =
        std::fs::read(fixture_root().join("producer-contract/ordinary-zero-change/signer.pczt"))
            .unwrap();
    let request = SigningRequest::new(
        RequestId::new([0x7a; 32]),
        NetworkId::Testnet,
        account.account_commitment,
        pczt,
    )
    .unwrap();
    let prepared = identity
        .prepare_signing_request(
            SpendPolicy::provisional(NetworkId::Testnet),
            one_member_round(request),
            limits(),
        )
        .unwrap();

    let (_, member, _) = prepared.member_reviews_with_hashes().next().unwrap();
    assert!(
        member
            .payment()
            .unwrap()
            .outputs
            .iter()
            .any(|output| { output.pool != ReviewPool::Transparent && output.amount_zat == 0 })
    );
    crate::wire_binding_vectors::assert_vector(
        "independent-zero-output-aggregate-binding",
        prepared.review().binding().as_bytes(),
    );
}

#[derive(Clone, Copy)]
struct ExpectedPool {
    pool: PoolId,
    input_zat: u64,
    owned_output_zat: u64,
    external_output_zat: u64,
    net_zat: i128,
}

#[derive(Clone, Copy)]
struct ProducerCase {
    fixture: &'static str,
    network: NetworkId,
    fee_zat: u64,
    total_leaving_zat: u64,
    pools: [ExpectedPool; 3],
}

fn fixture_root() -> PathBuf {
    Path::new(env!("CARGO_MANIFEST_DIR")).join("../../fixtures")
}

fn read_bound(root: &Path, manifest: &serde_json::Value, key: &str) -> Vec<u8> {
    let descriptor = &manifest["files"][key];
    let relative = descriptor["path"].as_str().unwrap_or(key);
    let bytes = std::fs::read(root.join(relative)).unwrap();
    assert_eq!(descriptor["bytes"].as_u64(), Some(bytes.len() as u64));
    assert_eq!(
        descriptor["sha256"].as_str(),
        Some(hex_sha256(&bytes).as_str())
    );
    bytes
}

fn hex_sha256(bytes: &[u8]) -> String {
    const HEX: &[u8; 16] = b"0123456789abcdef";
    let digest = Sha256::digest(bytes);
    let mut encoded = String::with_capacity(digest.len() * 2);
    for byte in digest {
        encoded.push(HEX[usize::from(byte >> 4)] as char);
        encoded.push(HEX[usize::from(byte & 0x0f)] as char);
    }
    encoded
}

fn public_vault(network: NetworkId) -> VaultMaterial {
    // Published BIP39 256-bit entropy-zero vector: 23 `abandon`, then `art`.
    // This is intentionally different from an SDK raw `[0; 32]` seed.
    let mut words = [0_u16; 24];
    words[23] = 102;
    let draft = VaultDraft::restore_for_network(&words, network).unwrap();

    draft.complete_restore().unwrap()
}

fn limits() -> SigningRoundLimits {
    SigningRoundLimits::new(64, 4096, 64, 8 * 1024 * 1024, 64).unwrap()
}

fn pool(
    pool: PoolId,
    input_zat: u64,
    owned_output_zat: u64,
    external_output_zat: u64,
    net_zat: i128,
) -> ExpectedPool {
    ExpectedPool {
        pool,
        input_zat,
        owned_output_zat,
        external_output_zat,
        net_zat,
    }
}

fn assert_review(review: &SigningRoundReview, case: ProducerCase) {
    assert_eq!(review.fee_zat(), case.fee_zat, "{} fee", case.fixture);
    assert_eq!(
        review.total_leaving_zat(),
        case.total_leaving_zat,
        "{} total leaving",
        case.fixture
    );
    assert_eq!(review.pools().len(), case.pools.len());
    for (actual, expected) in review.pools().iter().zip(case.pools) {
        assert_eq!(actual.pool(), expected.pool, "{} pool", case.fixture);
        assert_eq!(
            actual.input_zat(),
            expected.input_zat,
            "{} {:?} input",
            case.fixture,
            expected.pool
        );
        assert_eq!(
            actual.owned_output_zat(),
            expected.owned_output_zat,
            "{} {:?} owned output",
            case.fixture,
            expected.pool
        );
        assert_eq!(
            actual.external_output_zat(),
            expected.external_output_zat,
            "{} {:?} external output",
            case.fixture,
            expected.pool
        );
        assert_eq!(
            actual.net_zat(),
            expected.net_zat,
            "{} {:?} net",
            case.fixture,
            expected.pool
        );
    }
}

fn one_member_round(request: SigningRequest) -> SigningRoundRequest {
    SigningRoundRequest::new(
        LogicalOperationId::new(*request.request_id.as_bytes()),
        request.network,
        request.account_commitment,
        vec![SigningRoundRequestChild::new(0, request)],
    )
    .unwrap()
}

fn assert_complete_response(
    material: VaultMaterial,
    prepared: PreparedSigningRound,
) -> CompletedSigningRound {
    let request = prepared.request.clone();
    let aggregate_review = ReviewHash::new(*prepared.review().binding().as_bytes());
    let child_reviews = prepared
        .state
        .members()
        .map(|(_, member)| member)
        .zip(request.children())
        .map(|(member, child)| (child.ordinal(), *member.review_hash()))
        .collect::<Vec<_>>();
    let accessor_reviews = prepared
        .member_reviews_with_hashes()
        .map(|(ordinal, review, hash)| (ordinal, review.payment().expect("payment fixture"), hash))
        .map(|(ordinal, review, hash)| {
            assert_eq!(review.schema_version, 1);
            (ordinal, hash)
        })
        .collect::<Vec<_>>();
    assert_eq!(accessor_reviews, child_reviews);
    let expected_locations = prepared
        .state
        .members()
        .map(|(_, member)| member)
        .map(|member| {
            member
                .required_signatures()
                .iter()
                .map(|location| {
                    let pool = match location.pool {
                        ReviewPool::Transparent => PoolId::Transparent,
                        ReviewPool::Orchard => PoolId::Orchard,
                        ReviewPool::Ironwood => PoolId::Ironwood,
                        ReviewPool::QuantumSafe => PoolId::QuantumSafe,
                        ReviewPool::Sapling => panic!("Sapling is not admitted"),
                    };
                    (pool, location.action_index)
                })
                .collect::<Vec<_>>()
        })
        .collect::<Vec<_>>();
    let observed = prepared.review().binding();
    let operation = prepared.approve(observed).unwrap();
    let lease = *operation.lease_bytes();
    let authorized_identity = material.process_viewing_identity().unwrap();
    let completed = material
        .finish_signing_round_authorized(operation, &lease, &authorized_identity)
        .unwrap();

    let decoded = vizor_vault_protocol::signing_round::SigningRoundResponse::decode(
        completed.canonical_response(),
    )
    .unwrap();
    assert_eq!(&decoded, completed.response());
    decoded.verify_binding(&request, aggregate_review).unwrap();
    assert_eq!(decoded.children().len(), expected_locations.len());
    for (child, expected) in decoded.children().iter().zip(expected_locations) {
        let actual = child
            .signatures()
            .iter()
            .map(|signature| (signature.pool, signature.action_index))
            .collect::<Vec<_>>();
        assert_eq!(actual, expected);
        assert!(
            child
                .signatures()
                .iter()
                .all(|signature| signature.signature.as_ref() != [0; 64])
        );
    }
    completed
}

#[test]
fn public_bip39_vault_completes_all_retained_native_producer_rounds() {
    let ordinary = [
        pool(PoolId::Transparent, 0, 0, 0, 0),
        pool(PoolId::Orchard, 100_000, 70_000, 0, 30_000),
        pool(PoolId::Ironwood, 0, 0, 10_000, 0),
    ];
    let self_payment = [
        pool(PoolId::Transparent, 0, 0, 0, 0),
        pool(PoolId::Orchard, 100_000, 70_000, 0, 30_000),
        pool(PoolId::Ironwood, 0, 10_000, 0, -10_000),
    ];
    let maximum = [
        pool(PoolId::Transparent, 0, 0, 0, 0),
        pool(PoolId::Orchard, 0, 0, 0, 0),
        pool(PoolId::Ironwood, 120_000, 0, 105_000, 120_000),
    ];
    let cases = [
        ProducerCase {
            fixture: "testnet-ordinary",
            network: NetworkId::Testnet,
            fee_zat: 20_000,
            total_leaving_zat: 30_000,
            pools: ordinary,
        },
        ProducerCase {
            fixture: "testnet-self-payment",
            network: NetworkId::Testnet,
            fee_zat: 20_000,
            total_leaving_zat: 20_000,
            pools: self_payment,
        },
        ProducerCase {
            fixture: "testnet-maximum-no-change",
            network: NetworkId::Testnet,
            fee_zat: 15_000,
            total_leaving_zat: 120_000,
            pools: maximum,
        },
        ProducerCase {
            fixture: "mainnet-ordinary",
            network: NetworkId::Mainnet,
            fee_zat: 20_000,
            total_leaving_zat: 30_000,
            pools: ordinary,
        },
        ProducerCase {
            fixture: "mainnet-self-payment",
            network: NetworkId::Mainnet,
            fee_zat: 20_000,
            total_leaving_zat: 20_000,
            pools: self_payment,
        },
        ProducerCase {
            fixture: "mainnet-maximum-no-change",
            network: NetworkId::Mainnet,
            fee_zat: 15_000,
            total_leaving_zat: 120_000,
            pools: maximum,
        },
    ];

    for case in cases {
        let root = fixture_root()
            .join("native-producer-roundtrip")
            .join(case.fixture);
        let manifest: serde_json::Value =
            serde_json::from_slice(&std::fs::read(root.join("manifest.json")).unwrap()).unwrap();
        assert_eq!(manifest["fixture"].as_str(), Some(case.fixture));
        assert_eq!(
            manifest["network"].as_str(),
            Some(match case.network {
                NetworkId::Mainnet => "mainnet",
                NetworkId::Testnet => "testnet",
            })
        );
        assert_eq!(
            manifest["public_entropy_hex"].as_str(),
            Some("00".repeat(32).as_str())
        );

        let Message::AccountExport(export) = Message::decode_for_kind(
            MessageKind::Account,
            &read_bound(&root, &manifest, "account"),
        )
        .unwrap() else {
            panic!("{} account shape", case.fixture)
        };
        let round = SigningRoundRequest::decode(&read_bound(&root, &manifest, "request")).unwrap();
        assert_eq!(round.children().len(), 1);
        let request = round.children()[0].request().clone();
        let material = public_vault(case.network);
        let identity = material.process_viewing_identity().unwrap();
        assert_eq!(
            identity.signing_account().account_export().network,
            case.network
        );
        assert_eq!(request.account_commitment, export.account_commitment);
        assert_eq!(
            identity
                .signing_account()
                .account_export()
                .account_commitment,
            export.account_commitment
        );

        assert_eq!(
            request.account_commitment,
            identity
                .signing_account()
                .account_export()
                .account_commitment
        );

        let prepared = identity
            .prepare_signing_request(SpendPolicy::provisional(case.network), round, limits())
            .unwrap();
        assert_review(prepared.review(), case);
        assert_complete_response(material, prepared);
    }
}

#[test]
fn public_bip39_vault_preserves_finish_resource_classification() {
    let root = fixture_root()
        .join("native-producer-roundtrip")
        .join("testnet-ordinary");
    let manifest: serde_json::Value =
        serde_json::from_slice(&std::fs::read(root.join("manifest.json")).unwrap()).unwrap();
    let round = SigningRoundRequest::decode(&read_bound(&root, &manifest, "request")).unwrap();
    assert_eq!(round.children().len(), 1);
    let material = public_vault(NetworkId::Testnet);
    let identity = material.process_viewing_identity().unwrap();
    let prepared = identity
        .prepare_signing_request(
            SpendPolicy::provisional(NetworkId::Testnet),
            round,
            limits(),
        )
        .unwrap();
    let binding = prepared.review().binding();
    let operation = prepared.approve(binding).unwrap();
    let lease = *operation.lease_bytes();
    reset_bundle_sign_observer();
    fail_next_signing_round_finish_with_resource_limit();
    assert!(matches!(
        material.finish_signing_round(operation, &lease),
        Err(crate::native_vault::VaultSigningRoundFinishError::Round(
            SigningRoundFinishError::ResourceLimit
        ))
    ));
    assert_eq!(bundle_sign_observer(), 0);
}

#[test]
fn public_bip39_vault_cancels_the_verified_linked_tex_intermediate() {
    let root = fixture_root()
        .join("transparent-tex-operations")
        .join("linked-ordinary-shielded-parent-testnet");
    let manifest: serde_json::Value =
        serde_json::from_slice(&std::fs::read(root.join("manifest.json")).unwrap()).unwrap();
    assert_eq!(
        manifest["fixture"].as_str(),
        Some("linked-ordinary-shielded-parent-testnet")
    );
    assert_eq!(
        manifest["producer_manifest"]["mnemonic_entropy_hex"].as_str(),
        Some("00".repeat(32).as_str())
    );
    let Message::AccountExport(export) = Message::decode_for_kind(
        MessageKind::Account,
        &read_bound(&root, &manifest, "account.pb"),
    )
    .unwrap() else {
        panic!("linked account shape")
    };
    let request = SigningRoundRequest::decode(&read_bound(&root, &manifest, "request.pb")).unwrap();
    let request = linked_parent::declare_parent(request);
    assert_eq!(request.children().len(), 2);
    let material = public_vault(NetworkId::Testnet);
    let identity = material.process_viewing_identity().unwrap();
    assert_eq!(request.account_commitment(), export.account_commitment);
    assert!(
        identity
            .signing_account()
            .account_export()
            .same_account_and_fingerprint(&export)
    );

    assert_eq!(
        request.account_commitment(),
        identity
            .signing_account()
            .account_export()
            .account_commitment
    );
    let child_pczt = pczt::Pczt::parse(request.children()[1].request().pczt()).unwrap();
    let expected_parent_output = *child_pczt.transparent().inputs()[0].prevout_index();
    let prepared = identity
        .prepare_signing_request(
            SpendPolicy::provisional(NetworkId::Testnet),
            request.clone(),
            limits(),
        )
        .unwrap();
    assert_review(
        prepared.review(),
        ProducerCase {
            fixture: "linked-ordinary-shielded-parent-testnet",
            network: NetworkId::Testnet,
            fee_zat: 25_000,
            total_leaving_zat: 125_000,
            pools: [
                pool(PoolId::Transparent, 110_000, 110_000, 100_000, 0),
                pool(PoolId::Orchard, 0, 0, 0, 0),
                pool(PoolId::Ironwood, 250_000, 125_000, 0, 125_000),
            ],
        },
    );
    let [intermediate] = prepared.review().verified_intermediates() else {
        panic!("expected exactly one verified linked intermediate")
    };
    assert_eq!(intermediate.parent_ordinal(), 0);
    assert_eq!(intermediate.pool(), PoolId::Transparent);
    assert_eq!(intermediate.action_index(), expected_parent_output);
    assert_eq!(intermediate.value_zat(), 110_000);
    let completed = assert_complete_response(material, prepared);
    assert_eq!(completed.response().children().len(), 2);

    for failing in 0..2 {
        let mut prepared = identity
            .prepare_signing_request(
                SpendPolicy::provisional(NetworkId::Testnet),
                request.clone(),
                limits(),
            )
            .unwrap();
        prepared.revalidation_failure = Some(failing);
        let binding = prepared.review().binding();
        let operation = prepared.approve(binding).unwrap();
        let lease = *operation.lease_bytes();
        reset_bundle_sign_observer();
        assert!(matches!(
            public_vault(NetworkId::Testnet).finish_signing_round(operation, &lease),
            Err(crate::native_vault::VaultSigningRoundFinishError::Round(
                SigningRoundFinishError::Revalidation
            ))
        ));
        assert_eq!(bundle_sign_observer(), 0);
    }
}

#[test]
fn linked_tex_member_with_shielded_inputs_is_refused_before_review_or_signing() {
    let root = fixture_root()
        .join("transparent-tex-operations")
        .join("linked-ordinary-shielded-parent-testnet");
    let manifest: serde_json::Value =
        serde_json::from_slice(&std::fs::read(root.join("manifest.json")).unwrap()).unwrap();
    let request = SigningRoundRequest::decode(&read_bound(&root, &manifest, "request.pb")).unwrap();

    let parent = request.children()[0].request();
    let pczt = pczt::Pczt::parse(parent.pczt()).unwrap();
    let output = pczt.transparent().outputs().first().unwrap();
    let script = zcash_script::script::PubKey::parse(&zcash_script::script::Code(
        output.script_pubkey().clone(),
    ))
    .unwrap();
    let Some(transparent::address::TransparentAddress::PublicKeyHash(hash)) =
        transparent::address::TransparentAddress::from_script_pubkey(&script)
    else {
        panic!("public parent uses a P2PKH intermediate")
    };
    let tex =
        zcash_keys::address::Address::Tex(hash).encode(&zcash_protocol::consensus::TEST_NETWORK);
    // The TEX spelling preserves the exact script/value/transaction effects.
    // Rebuild the request and manifest hashes so rejection cannot be a stale digest.
    let changed = pczt::roles::updater::Updater::new(pczt)
        .update_transparent_with(|mut bundle| {
            bundle.update_output_with(0, |mut output| {
                output.set_user_address(tex);
                Ok(())
            })
        })
        .unwrap()
        .finish()
        .serialize()
        .unwrap();
    let changed_parent = SigningRequest::new(
        parent.request_id,
        parent.network,
        parent.account_commitment,
        changed,
    )
    .unwrap();
    let mut children = request.children().to_vec();
    children[0] = SigningRoundRequestChild::new(0, changed_parent);
    let request = SigningRoundRequest::new(
        request.operation_id(),
        request.network(),
        request.account_commitment(),
        children,
    )
    .unwrap();
    let material = public_vault(NetworkId::Testnet);
    let identity = material.process_viewing_identity().unwrap();
    let result = identity.signing_account().validate_member(
        SpendPolicy::provisional(NetworkId::Testnet),
        request.children()[0].request(),
        vizor_vault_core::spend::SpendScope::Single,
    );
    assert!(matches!(
        result,
        Err(vizor_vault_core::spend::SpendError::UnsupportedShape(
            "TEX transparent-only source"
        ))
    ));
    reset_bundle_sign_observer();
    assert!(
        identity
            .prepare_signing_request(
                SpendPolicy::provisional(NetworkId::Testnet),
                request,
                limits(),
            )
            .is_err()
    );
    assert_eq!(bundle_sign_observer(), 0);
}

#[test]
fn independent_split_parent_has_no_future_dependency_authority() {
    for fixture in [
        "linked-ordinary-shielded-parent-testnet",
        "linked-ordinary-transparent-parent-testnet",
    ] {
        let root = fixture_root()
            .join("transparent-tex-operations")
            .join(fixture);
        let descriptor: serde_json::Value =
            serde_json::from_slice(&std::fs::read(root.join("manifest.json")).unwrap()).unwrap();
        let linked =
            SigningRoundRequest::decode(&read_bound(&root, &descriptor, "request.pb")).unwrap();
        let linked = linked_parent::declare_parent(linked);
        let identity = public_vault(linked.network())
            .process_viewing_identity()
            .unwrap();
        let policy = SpendPolicy::provisional(linked.network());
        let together = identity
            .prepare_signing_request(policy, linked.clone(), limits())
            .unwrap();
        assert_eq!(together.review().verified_intermediates().len(), 1);
        // A detached parent is reviewed independently; a missing future child
        // cannot cancel its external value or confer a terminal-change exception.
        let parent = one_member_round(linked.children()[0].request().clone());
        reset_bundle_sign_observer();
        let prepared = identity
            .prepare_signing_request(policy, parent, limits())
            .unwrap();
        assert!(prepared.review().verified_intermediates().is_empty());
        let child = one_member_round(linked.children()[1].request().clone());
        let child = identity
            .prepare_signing_request(policy, child, limits())
            .unwrap();
        assert!(child.review().verified_intermediates().is_empty());
        assert!(
            prepared.review().total_leaving_zat() + child.review().total_leaving_zat()
                > together.review().total_leaving_zat()
        );
        assert_eq!(bundle_sign_observer(), 0);
    }
}

#[path = "../../../test-support/linked_parent.rs"]
mod linked_parent;
