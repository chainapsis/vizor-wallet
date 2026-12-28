use super::*;
use crate::{
    native_vault::VaultDraft, native_vault::VaultMaterial,
    native_vault::process_viewing_identity_from_raw_seed_for_test, spend::bundle_sign_observer,
    spend::reset_bundle_sign_observer,
};
use vizor_vault_core::{
    RequestId, SigningRequest, governance::GovernanceContext, governance::PaddingOpening,
    governance::RealNoteOpening, governance::context_key, signing_account::SigningAccountContext,
    signing_round_verification as rounds, signing_round_verification::SigningPurpose,
};
use vizor_vault_protocol::logical_manifest::LogicalOperationId;
use vizor_vault_protocol::signing_round::SigningRoundRequestChild;
#[path = "../../../test-support/governance/governance_fixture.rs"]
mod fixtures;
#[path = "../../../test-support/governance/governance.rs"]
mod support;

mod recoverable {
    use super::fixtures::Fixture;

    macro_rules! fixture {
        ($name:literal, $($index:literal),+) => { Fixture {
            manifest: include_str!(concat!("../../../../fixtures/governance-bip39-v1/", $name, "/manifest.json")),
            pairing: include_bytes!(concat!("../../../../fixtures/governance-bip39-v1/", $name, "/account-export.pb")),
            pczts: &[$(include_bytes!(concat!("../../../../fixtures/governance-bip39-v1/", $name, "/bundle-", $index, ".pczt"))),+],
            signatures: &[$(include_bytes!(concat!("../../../../fixtures/governance-bip39-v1/", $name, "/bundle-", $index, "-reference-signature.bin"))),+],
        } };
    }

    pub const FIXTURES: [Fixture; 8] = [
        fixture!("mainnet-1-notes", "0"),
        fixture!("mainnet-5-notes", "0"),
        fixture!("mainnet-6-notes", "0", "1"),
        fixture!("mainnet-10-notes", "0", "1"),
        fixture!("testnet-1-notes", "0"),
        fixture!("testnet-5-notes", "0"),
        fixture!("testnet-6-notes", "0", "1"),
        fixture!("testnet-10-notes", "0", "1"),
    ];
}

fn limits() -> SigningRoundLimits {
    SigningRoundLimits::new(64, 4096, 64, 256 * 1024, 64).unwrap()
}
fn request(f: &fixtures::Fixture) -> SigningRoundRequest {
    let account = fixtures::account(f);
    let children: Vec<_> = (0..f.pczts.len())
        .map(|index| {
            let mut id = [0x59; 32];
            id[0] = index as u8;
            SigningRoundRequestChild::new(
                index as u32,
                SigningRequest::new(
                    RequestId::new(id),
                    account.account_export().network,
                    account.account_export().account_commitment,
                    fixtures::decorate(f, index),
                )
                .unwrap(),
            )
        })
        .collect();
    SigningRoundRequest::new(
        LogicalOperationId::new([0x54; 32]),
        account.account_export().network,
        account.account_export().account_commitment,
        children,
    )
    .unwrap()
}
fn public_vault(f: &fixtures::Fixture) -> VaultMaterial {
    let network = fixtures::account(f).account_export().network;
    // Published BIP39 256-bit entropy-zero vector: 23 `abandon`, then `art`.
    let mut words = [0_u16; 24];
    words[23] = 102;
    let draft = VaultDraft::restore_for_network(&words, network).unwrap();

    draft.complete_restore().unwrap()
}

fn identity(f: &fixtures::Fixture) -> VaultProcessViewingIdentity {
    let value: serde_json::Value = serde_json::from_str(f.manifest).unwrap();
    let seed: [u8; 64] = support::bytes(&value["public_synthetic_seed_hex"]);
    let network = fixtures::account(f).account_export().network;
    process_viewing_identity_from_raw_seed_for_test(network, &seed).unwrap()
}

#[test]
fn member_review_payload_keeps_its_initial_allocation_for_multiple_members() {
    let f = &recoverable::FIXTURES[3];
    let identity = identity(f);
    let request = request(f);
    let prepared = identity
        .prepare_signing_request(
            SpendPolicy::provisional(request.network()),
            request,
            limits(),
        )
        .unwrap();
    assert_eq!(prepared.member_reviews().len(), 2);
    let payload = prepared.encode_member_review_payload().unwrap();
    assert_eq!(payload.capacity(), payload.len());
    assert_eq!(&payload[..9], b"SRVW\x02\x00\x00\x00\x02");
}

#[test]
fn voting_round_prepares_original_raw_sdk_pczt_mapping() {
    for f in &fixtures::FIXTURES {
        let identity = identity(f);
        let request = request(f);
        let policy = SpendPolicy::provisional(request.network());
        let prepared = identity
            .prepare_signing_request(policy, request.clone(), limits())
            .unwrap();
        assert_eq!(
            prepared.review().purpose(),
            SigningPurpose::VotingDelegation
        );
        let payload = prepared.encode_member_review_payload().unwrap();
        assert!(payload.starts_with(b"SRVW\x02"));
        assert_eq!(payload[13], 1);
        let pure = rounds::prepare_request(
            identity.signing_account(),
            policy,
            request.clone(),
            limits(),
        )
        .unwrap();
        assert_eq!(prepared.review(), pure.review());
        assert_eq!(prepared.member_reviews().len(), request.children().len());
        assert_eq!(
            prepared.response_projection(400),
            pure.response_projection(400)
        );
        assert_eq!(
            f.signatures
                .iter()
                .filter(|value| value.len() == 64)
                .count(),
            f.pczts.len()
        );
    }
}

#[test]
fn voting_round_rejects_an_unobserved_review_binding() {
    let f = &fixtures::FIXTURES[3];
    let identity = identity(f);
    let request = request(f);
    let policy = SpendPolicy::provisional(request.network());
    let prepared = identity
        .prepare_signing_request(policy, request.clone(), limits())
        .unwrap();
    let wrong = identity
        .prepare_signing_request(
            policy,
            crate::test_support::different_round_request(&request),
            limits(),
        )
        .unwrap()
        .review()
        .binding();
    assert!(matches!(
        prepared.approve(wrong),
        Err(SigningRoundApprovalError::BindingMismatch)
    ));
}

#[test]
fn voting_signs_and_verifies_without_an_embedded_viewing_key() {
    let f = &recoverable::FIXTURES[0];
    let material = public_vault(f);
    let identity = material.process_viewing_identity().unwrap();
    let account = identity.signing_account();
    let original = request(f);
    let child = original.children()[0].request();
    let pczt = pczt::roles::redactor::Redactor::new(pczt::Pczt::parse(child.pczt()).unwrap())
        .redact_ironwood_with(|mut bundle| bundle.redact_action(0, |mut a| a.clear_spend_fvk()))
        .finish()
        .serialize()
        .unwrap();
    let request = SigningRoundRequest::new(
        original.operation_id(),
        original.network(),
        child.account_commitment,
        vec![SigningRoundRequestChild::new(
            0,
            SigningRequest::new(
                child.request_id,
                child.network,
                child.account_commitment,
                pczt,
            )
            .unwrap(),
        )],
    )
    .unwrap();
    let policy = SpendPolicy::provisional(request.network());
    let peer = rounds::prepare_request(account, policy, request.clone(), limits()).unwrap();
    let prepared = identity
        .prepare_signing_request(policy, request, limits())
        .unwrap();
    let binding = prepared.review().binding();
    let operation = prepared.approve(binding).unwrap();
    let lease = *operation.lease_bytes();
    let completed = material.finish_signing_round(operation, &lease).unwrap();
    peer.verify_response(completed.canonical_response())
        .unwrap();
}

#[test]
fn voting_round_revalidates_every_member_before_the_first_signature() {
    let f = &recoverable::FIXTURES[3];
    let request = request(f);
    let policy = SpendPolicy::provisional(request.network());
    assert!(request.children().len() > 1);

    for changed in 0..request.children().len() {
        let material = public_vault(f);
        let identity = material.process_viewing_identity().unwrap();
        let mut prepared = identity
            .prepare_signing_request(policy, request.clone(), limits())
            .unwrap();
        prepared.revalidation_failure = Some(changed);
        let binding = prepared.review().binding();
        let operation = prepared.approve(binding).unwrap();
        let lease = *operation.lease_bytes();

        reset_bundle_sign_observer();
        assert!(matches!(
            material.finish_signing_round(operation, &lease),
            Err(crate::native_vault::VaultSigningRoundFinishError::Round(
                SigningRoundFinishError::Revalidation
            ))
        ));
        assert_eq!(bundle_sign_observer(), 0, "member {changed}");
    }
}

#[test]
fn voting_request_review_byte_limit_accepts_exact_and_rejects_one_less() {
    let f = &fixtures::FIXTURES[3];
    let identity = identity(f);
    let request = request(f);
    super::tests::assert_review_byte_boundary(&identity, &request, 256 * 1024);
}
