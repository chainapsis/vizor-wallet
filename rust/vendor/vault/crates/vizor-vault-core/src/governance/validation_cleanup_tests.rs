use super::*;
use zeroize::Zeroizing;

fn review() -> GovernanceReview {
    GovernanceReview {
        request_id: [1; 32],
        request_digest: [2; 32],
        network: crate::ReviewNetwork::Mainnet,
        account_commitment: [3; 32],
        consensus_branch_id: 0xc8e71055,
        round_id: [4; 32],
        round_name: "Public synthetic cleanup election".into(),
        snapshot_height: 3_500_000,
        raw_amount_zat: 25_000_000,
        delegated_amount_zat: 25_000_000,
        ballot_count: 2,
        hotkey_address: "u1publicsyntheticcleanupfixture".into(),
        hotkey_receiver: [5; 43],
        effect_hash: [6; 32],
        shielded_sighash: [7; 32],
        context_digest: [8; 32],
    }
}

#[test]
fn canonical_review_encoder_returns_a_zeroizing_internal_owner() {
    let encoded: Zeroizing<Vec<u8>> = encode_review(
        &review(),
        crate::spend::PROVISIONAL_MAX_REVIEW_PROTOBUF_BYTES,
    )
    .unwrap();
    assert!(!encoded.is_empty());
    assert_eq!(encode_review(&review(), encoded.len()).unwrap(), encoded);
    assert_eq!(
        encode_review(&review(), encoded.len() - 1).unwrap_err(),
        GovernanceValidationError::Resource
    );
}

#[test]
fn canonical_review_rejects_every_insufficient_buffer_without_partial_output() {
    let size = encode_review(
        &review(),
        crate::spend::PROVISIONAL_MAX_REVIEW_PROTOBUF_BYTES,
    )
    .unwrap()
    .len();
    for limit in 0..size {
        assert!(matches!(
            encode_review(&review(), limit),
            Err(GovernanceValidationError::Resource)
        ));
    }
}
