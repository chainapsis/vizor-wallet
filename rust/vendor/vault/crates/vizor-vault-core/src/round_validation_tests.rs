use super::*;
use crate::governance::{GovernanceContext, PaddingOpening, RealNoteOpening, context_key};
use vizor_vault_protocol::{
    Message, MessageKind, RequestId, logical_manifest::LogicalOperationId,
    signing_round::SigningRoundRequestChild,
};
#[path = "../../test-support/governance/governance_fixture.rs"]
mod fixtures;
#[path = "../../test-support/governance/governance.rs"]
mod support;

fn limits() -> SigningRoundLimits {
    SigningRoundLimits::for_signing_request().unwrap()
}
fn payment() -> (SigningAccountContext, SigningRoundRequest) {
    let Message::AccountExport(export) = Message::decode_for_kind(
        MessageKind::Account,
        include_bytes!(
            "../../../fixtures/signing-round-v1/testnet/base-ordinary-ironwood/account-export.pb"
        ),
    )
    .unwrap() else {
        panic!("public account")
    };
    (
        SigningAccountContext::from_account_export(&export).unwrap(),
        SigningRoundRequest::decode(
            include_bytes!(
                "../../../fixtures/signing-round-v1/testnet/base-ordinary-ironwood/rounds/000-request.pb"
            ),
        ).unwrap(),
    )
}
fn voting(f: &fixtures::Fixture) -> SigningRoundRequest {
    let c = fixtures::account(f);
    let export = c.account_export();
    SigningRoundRequest::new(
        LogicalOperationId::new([0x82; 32]),
        export.network,
        export.account_commitment,
        (0..f.pczts.len())
            .map(|i| {
                SigningRoundRequestChild::new(
                    i as u32,
                    SigningRequest::new(
                        RequestId::new([i as u8 + 1; 32]),
                        export.network,
                        export.account_commitment,
                        fixtures::decorate(f, i),
                    )
                    .unwrap(),
                )
            })
            .collect(),
    )
    .unwrap()
}

#[test]
fn voting_response_checks_the_reviewed_sighash_with_a_valid_signature() {
    use crate::governance::{GovernanceValidationError, validate_delegation};
    use vizor_vault_protocol::{ActionSignature, PoolId, SigningResponse};

    let fixture = &fixtures::FIXTURES[0];
    let context = fixtures::account(fixture);
    let round = voting(fixture);
    let request = round.children()[0].request();
    let mut validated =
        validate_delegation(&context, SpendPolicy::provisional(round.network()), request).unwrap();
    let response = SigningResponse::new(
        request.request_id,
        request.account_commitment,
        request.request_digest,
        *validated.review_hash(),
        vec![ActionSignature {
            pool: PoolId::Ironwood,
            action_index: 0,
            signature: fixture.signatures[0].into(),
        }],
    )
    .unwrap();
    validated.verify_response(&response).unwrap();
    validated.invalidate_sighash_for_test();
    assert_eq!(
        validated.verify_response(&response),
        Err(GovernanceValidationError::Verification)
    );
}

#[test]
fn every_voting_member_rejects_a_changed_review_before_native_signing() {
    for f in &fixtures::FIXTURES {
        assert_eq!(f.signatures.len(), f.pczts.len());
        let c = fixtures::account(f);
        let req = voting(f);
        for changed in 0..req.children().len() {
            let mut p = prepare(
                &c,
                SpendPolicy::provisional(req.network()),
                req.clone(),
                limits(),
            )
            .unwrap();
            p.state.members[changed]
                .inner
                .invalidate_review_hash_for_test();
            let (_, members, _, _) = p.into_parts();
            for (i, m) in members.into_iter().enumerate() {
                assert_eq!(m.revalidate_exact(&c).is_err(), i == changed);
            }
        }
    }
}
#[test]
fn both_facades_keep_exact_review_and_recomputation_rechecks_identity_order_and_limits() {
    let (c, req) = payment();
    let policy = SpendPolicy::provisional(req.network());
    let native = prepare(&c, policy, req.clone(), limits()).unwrap();
    let pure =
        crate::signing_round_verification::prepare_request(&c, policy, req.clone(), limits())
            .unwrap();
    assert_eq!(native.review(), pure.review());
    assert_eq!(
        native.state.members[0].canonical_review_bytes().unwrap(),
        pure.state.members[0].canonical_review_bytes().unwrap()
    );
    let refs = native.members().collect::<Vec<_>>();
    assert_eq!(
        recompute_candidate_review(&req, &refs, &limits()).unwrap(),
        *native.review()
    );
    assert!(recompute_candidate_review(&req, &[(1, refs[0].1)], &limits()).is_err());
    let unrelated = SigningRoundRequest::new(
        LogicalOperationId::new([0x83; 32]),
        req.network(),
        req.account_commitment(),
        vec![SigningRoundRequestChild::new(
            0,
            SigningRequest::new(
                RequestId::new([0x84; 32]),
                req.network(),
                req.account_commitment(),
                req.children()[0].request().pczt().to_vec(),
            )
            .unwrap(),
        )],
    )
    .unwrap();
    assert!(recompute_candidate_review(&unrelated, &refs, &limits()).is_err());
    use vizor_vault_protocol::signing_limits::{
        ACCOUNTED_REVIEW_BYTES, FACTS, MEMBERS, SIGNATURES,
    };
    assert!(
        recompute_candidate_review(
            &req,
            &refs,
            &SigningRoundLimits::new(MEMBERS, 1, SIGNATURES, ACCOUNTED_REVIEW_BYTES, MEMBERS)
                .unwrap()
        )
        .is_err()
    );
    assert!(
        recompute_candidate_review(
            &req,
            &refs,
            &SigningRoundLimits::new(MEMBERS, FACTS, SIGNATURES, 1, MEMBERS).unwrap()
        )
        .is_err()
    );
    let mut changed = prepare(&c, policy, req, limits()).unwrap();
    changed.state.members[0]
        .inner
        .invalidate_review_hash_for_test();
    let (_, mut members, _, _) = changed.into_parts();
    assert!(members.remove(0).revalidate_exact(&c).is_err());
}
#[test]
fn mixed_purpose_is_rejected_in_either_order() {
    let (c, payment) = payment();
    let f = &fixtures::FIXTURES[4];
    let vc = fixtures::account(f);
    let vote = voting(f);
    let p = prepare(
        &c,
        SpendPolicy::provisional(payment.network()),
        payment.clone(),
        limits(),
    )
    .unwrap();
    let v = prepare(
        &vc,
        SpendPolicy::provisional(vote.network()),
        vote,
        limits(),
    )
    .unwrap();
    let pm = SigningMemberRef::from(&p.state.members[0]);
    let vm = SigningMemberRef::from(&v.state.members[0]);
    // The union boundary is checked before account-specific graph construction.
    let child = payment.children()[0].request();
    let other = SigningRequest::new(
        RequestId::new([0x85; 32]),
        child.network,
        child.account_commitment,
        child.pczt().to_vec(),
    )
    .unwrap();
    let req = SigningRoundRequest::new(
        LogicalOperationId::new([0x86; 32]),
        child.network,
        child.account_commitment,
        vec![
            SigningRoundRequestChild::new(0, child.clone()),
            SigningRoundRequestChild::new(1, other),
        ],
    )
    .unwrap();
    for refs in [[(0, pm), (1, vm)], [(0, vm), (1, pm)]] {
        assert_eq!(
            crate::signing_round_verification::compute_candidate_review(&req, &refs, &limits())
                .unwrap_err(),
            SigningRoundPrepareError::MixedPurpose
        );
    }
}

/// The Companion producer's Immediate migration shapes, each as one
/// independent request on the current round path. `request.pb` beside each
/// signer PCZT is that request. The producer's account is the raw zero seed,
/// which no native vault can hold. Rewrite the envelopes with
/// VAULT_WRITE_ADAPTER_CONTRACTS=1.
#[test]
fn immediate_migration_producer_shapes_are_admitted_as_independent_requests() {
    use crate::spend::{OutputRole, ReviewPool};
    use vizor_vault_protocol::NetworkId;

    let export = crate::public_test_contexts::export(NetworkId::Testnet, "payment");
    let account = SigningAccountContext::from_account_export(&export).unwrap();
    for (id, inputs) in [(0x61u8, 1usize), (0x62, 16), (0x63, 17)] {
        let directory = std::path::Path::new(env!("CARGO_MANIFEST_DIR"))
            .join("../../fixtures/producer-contract")
            .join(format!("immediate-migration-{inputs}-inputs"));
        let manifest: serde_json::Value =
            serde_json::from_slice(&std::fs::read(directory.join("manifest.json")).unwrap())
                .unwrap();
        let request = SigningRoundRequest::new(
            LogicalOperationId::new([id; 32]),
            export.network,
            export.account_commitment,
            vec![SigningRoundRequestChild::new(
                0,
                SigningRequest::new(
                    RequestId::new([id; 32]),
                    export.network,
                    export.account_commitment,
                    std::fs::read(directory.join("signer.pczt")).unwrap(),
                )
                .unwrap(),
            )],
        )
        .unwrap();
        let envelope = request.encode().unwrap();
        if std::env::var("VAULT_WRITE_ADAPTER_CONTRACTS").as_deref() == Ok("1") {
            std::fs::write(directory.join("request.pb"), &envelope).unwrap();
        }
        assert_eq!(
            std::fs::read(directory.join("request.pb")).unwrap(),
            envelope,
            "stale envelope for {inputs} inputs"
        );

        let prepared = crate::signing_round_verification::prepare_request(
            &account,
            SpendPolicy::provisional(export.network),
            SigningRoundRequest::decode(&envelope).unwrap(),
            limits(),
        )
        .unwrap();
        let mut reviews = prepared.member_reviews();
        let review = reviews.next().unwrap().1.payment().unwrap();
        assert!(reviews.next().is_none());
        assert_eq!(review.required_signatures.len(), inputs);
        assert_eq!(review.external_payment_zat, 0);
        assert_eq!(review.fee_zat, manifest["details"]["fee_zat"]);
        let paid: Vec<_> = review
            .outputs
            .iter()
            .filter(|output| output.amount_zat > 0)
            .collect();
        // One Ironwood output of the account's own, and no change.
        assert_eq!(paid.len(), 1);
        assert_eq!(paid[0].pool, ReviewPool::Ironwood);
        assert_eq!(paid[0].role, OutputRole::OwnedInternal);
        assert_eq!(paid[0].amount_zat, manifest["details"]["migrated_zat"]);
    }
}
